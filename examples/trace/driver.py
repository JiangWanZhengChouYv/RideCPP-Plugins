"""One private LLDB session per document. Only JSON lines cross the host boundary."""
import codecs
import json
import os
import select
import shlex
import signal
import subprocess
import sys
import tempfile
import time


def emit(kind, **fields):
    print(json.dumps(dict(kind=kind, **fields), ensure_ascii=False), flush=True)


class Commands:
    def __init__(self):
        self.pending = b""

    def read(self, timeout):
        if b"\n" not in self.pending:
            if not select.select([0], [], [], timeout)[0]:
                return
            block = os.read(0, 65536)
            if not block:
                raise EOFError
            self.pending += block
            if b"\n" not in self.pending:
                return
        line, self.pending = self.pending.split(b"\n", 1)
        command = json.loads(line)
        if command.get("action") == "stop":
            raise EOFError
        return command


def load_lldb():
    try:
        path = subprocess.check_output(["/usr/bin/xcrun", "lldb", "-P"],
                                       stderr=subprocess.PIPE, timeout=8, text=True).strip()
        sys.path.insert(0, path)
        import lldb
        return lldb
    except (ImportError, OSError, subprocess.SubprocessError) as exc:
        raise RuntimeError("无法载入 LLDB，请检查 Xcode 和开发者命令行工具。") from exc


def version(path):
    info = os.stat(path)
    return info.st_dev, info.st_ino, info.st_mtime_ns, info.st_size


def check_source(config):
    if version(config["path"]) != config["version"]:
        raise RuntimeError("磁盘上的源码已改变，请重新推演。")


def compile_program(config, work, commands):
    # Pass arguments directly, never through a shell.
    compiler = config["compiler"]
    if not os.path.isabs(compiler) or not os.access(compiler, os.X_OK):
        raise RuntimeError("找不到编译器，请检查 RideCPP 设置。")
    flags = shlex.split(config.get("flags", ""))
    args = [compiler, "-std=" + config["standard"], *flags, "-g", "-O0", "-fno-omit-frame-pointer"]
    binary = os.path.join(work, "program")
    # Darwin clang invokes dsymutil automatically with -g in single-file mode.
    args.extend([config["path"], "-o", binary])
    with tempfile.TemporaryFile(dir=work) as log:
        proc = subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=log, stderr=log,
                                cwd=os.path.dirname(config["path"]), start_new_session=True,
                                env=dict(os.environ, TMPDIR=work))
        try:
            deadline = time.monotonic() + 90
            while proc.poll() is None:
                commands.read(.03)
                if time.monotonic() > deadline:
                    raise RuntimeError("编译超时，请检查编译参数。")
        finally:
            if proc.poll() is None:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                proc.wait()
        if proc.returncode:
            log.seek(0)
            raise RuntimeError("编译失败\n" + log.read(4096).decode(errors="replace"))
    return binary


def scalar(value):
    if not value or value.GetError().Fail():
        return None
    raw = value.GetValue()
    return raw[:100] if raw is not None else None


def dimension(value_type):
    if not value_type.IsArrayType():
        return 0
    return value_type.GetByteSize() // max(1, value_type.GetArrayElementType().GetByteSize())


def variable(value, line, pages, frame_key):
    value = value.GetNonSyntheticValue()
    name = value.GetName() or "?"
    declaration = value.GetDeclaration().GetLine()
    if declaration > line and value.GetValueType() == lldb.eValueTypeVariableLocal:
        return
    key = f"{frame_key}:{name}:{declaration}:{value.GetLoadAddress()}"
    item = dict(key=key, name=name[:80], type=(value.GetTypeName() or "?")[:80])
    # At the declaration the debugger can expose stale stack bytes before initialization.
    if declaration == line and value.GetValueType() == lldb.eValueTypeVariableLocal:
        return item
    typ = value.GetType().GetCanonicalType()
    length = dimension(typ)
    if not length:
        return dict(item, value=scalar(value))
    width = dimension(typ.GetArrayElementType())
    if width and dimension(typ.GetArrayElementType().GetArrayElementType()):
        return item
    rows, cols = (length, width) if width else (1, length)
    page_size = 4 if width else 12
    row, col = pages.get(key, (0, 0))
    row = max(0, min(row, (rows - 1) // 4 * 4))
    col = max(0, min(col, (cols - 1) // page_size * page_size))
    cells = []
    for i in range(row, min(row + 4, rows)):
        array = value.GetChildAtIndex(i) if width else value
        cells.append([scalar(array.GetChildAtIndex(j))
                      for j in range(col, min(col + page_size, cols))])
    return dict(item, grid=dict(matrix=bool(width), rows=rows, cols=cols,
                                row=row, col=col, cells=cells))


def source_line(frame, path):
    entry = frame.GetLineEntry()
    if not entry or not entry.GetLine() or entry.GetLine() == 0xffffffff:
        return
    file = entry.GetFileSpec().fullpath
    if file and os.path.realpath(file) == path:
        return entry.GetLine()


def snapshot(thread, path, pages):
    frames = []
    budget = 64
    truncated = False
    active = set()
    for i in range(min(thread.GetNumFrames(), 64)):
        frame = thread.GetFrameAtIndex(i)
        line = source_line(frame, path)
        if not line:
            continue
        if len(frames) == 24:
            truncated = True
            break
        name = (frame.GetFunctionName() or "?")[:120]
        key = f"{name}:{frame.GetCFA()}"
        values = []
        frame_data = dict(key=key, name=name, line=line, variables=values)
        frames.append(frame_data)
        for value in frame.GetVariables(True, True, i == 0, True):
            if value.GetValueType() in (lldb.eValueTypeVariableGlobal, lldb.eValueTypeVariableStatic):
                file = value.GetDeclaration().GetFileSpec().fullpath
                if not file or os.path.realpath(file) != path:
                    continue
            if not budget:
                frame_data["limited"] = True
                break
            item = variable(value, line, pages, key)
            if item:
                values.append(item)
                active.add(item["key"])
                budget -= 1
    for key in set(pages) - active:
        del pages[key]
    if not frames:
        raise RuntimeError("没有可用的源文件位置。")
    emit("snapshot", frames=frames, truncated=truncated)


class Console:
    """Separate pipes keep arbitrary program output out of the JSON protocol."""
    def __init__(self, work, launch):
        inp = os.path.join(work, "stdin")
        out = os.path.join(work, "stdout")
        for path in (inp, out):
            os.mkfifo(path, 0o600)
        self.reader = os.open(inp, os.O_RDONLY | os.O_NONBLOCK)
        self.writer = os.open(inp, os.O_WRONLY | os.O_NONBLOCK)
        self.output = os.open(out, os.O_RDONLY | os.O_NONBLOCK)
        self.pending = b""
        self.decoder = codecs.getincrementaldecoder("utf-8")("replace")
        self.remaining = 65536
        self.end = False
        launch.AddOpenFileAction(0, inp, True, False)
        launch.AddOpenFileAction(1, out, False, True)
        launch.AddOpenFileAction(2, out, False, True)

    def pump(self):
        if self.pending:
            try:
                self.pending = self.pending[os.write(self.writer, self.pending):]
            except BlockingIOError:
                pass
        elif self.end and self.writer is not None:
            os.close(self.writer)
            self.writer = None
        for _ in range(16):
            try:
                data = os.read(self.output, 8192)
            except BlockingIOError:
                return
            if not data:
                return
            if self.remaining:
                text = self.decoder.decode(data[:self.remaining])
                self.remaining = max(0, self.remaining - len(data))
                emit("output", text=text + ("" if self.remaining else "\n… 输出已截断"))


def debug(debugger, binary, config, work, commands):
    target = debugger.CreateTarget(binary)
    entry = target.BreakpointCreateByName("main")
    if not entry.GetNumLocations():
        raise RuntimeError("未找到 main，请检查调试信息和编译参数。")
    entry.SetOneShot(True)
    launch = lldb.SBLaunchInfo(shlex.split(config.get("arguments", "")))
    launch.SetLaunchFlags(launch.GetLaunchFlags() & ~lldb.eLaunchFlagStopAtEntry)
    launch.SetWorkingDirectory(os.path.dirname(config["path"]))
    console = Console(work, launch)
    console.pending = config.get("input", "").encode()
    error = lldb.SBError()
    process = target.Launch(launch, error)
    try:
        if error.Fail() or not process.IsValid():
            raise RuntimeError(f"无法启动调试，请检查开发者工具权限。{error}")
        drive(debugger.GetListener(), process, console, commands, config)
    finally:
        if process.IsValid() and process.GetState() != lldb.eStateExited:
            process.Kill()


def drive(listener, process, console, commands, config):
    path = os.path.realpath(config["path"])
    last_check = 0
    thread = None
    pages = {}
    skips = 0
    while True:
        if time.monotonic() - last_check >= .3:
            check_source(config)
            last_check = time.monotonic()
        console.pump()
        event = lldb.SBEvent()
        if listener.GetNextEvent(event):
            if not lldb.SBProcess.EventIsProcessEvent(event):
                continue
            state = lldb.SBProcess.GetStateFromEvent(event)
            if state == lldb.eStateExited:
                console.pump()
                emit("exit", text=f"程序结束 · 退出码 {process.GetExitStatus()}")
                return
            if state in (lldb.eStateDetached, lldb.eStateCrashed):
                raise RuntimeError("调试连接中断或程序崩溃。")
            if state != lldb.eStateStopped or lldb.SBProcess.GetRestartedFromEvent(event):
                continue
            thread = process.GetSelectedThread()
            if thread.GetStopReason() in (lldb.eStopReasonException, lldb.eStopReasonSignal):
                raise RuntimeError(thread.GetStopDescription(200) or "程序异常停止。")
            if not source_line(thread.GetFrameAtIndex(0), path):
                skips += 1
                if skips > 32:
                    raise RuntimeError("无法返回当前源文件。")
                if any(source_line(thread.GetFrameAtIndex(i), path)
                       for i in range(1, min(64, thread.GetNumFrames()))):
                    thread.StepOut()
                else:
                    process.Continue()
                thread = None
                continue
            skips = 0
            snapshot(thread, path, pages)
        command = commands.read(.05 if thread else .008)
        if not command:
            continue
        action = command["action"]
        if action == "input":
            console.pending += command["text"].encode()
        elif action == "eof":
            console.end = True
        elif thread and action == "page":
            pages[command["key"]] = command["row"], command["col"]
            snapshot(thread, path, pages)
        elif thread and action in ("next", "into", "out"):
            {"next": thread.StepOver, "into": thread.StepInto, "out": thread.StepOut}[action]()
            thread = None


def main():
    global lldb
    commands = Commands()
    config = None
    while config is None:
        config = commands.read(None)
    config["version"] = version(config["path"])
    lldb = load_lldb()
    with tempfile.TemporaryDirectory(prefix="ridecpp-trace-") as work:
        binary = compile_program(config, work, commands)
        check_source(config)
        emit("launch")
        debugger = lldb.SBDebugger.Create(False)
        debugger.SetAsync(True)
        try:
            debug(debugger, binary, config, work, commands)
        finally:
            lldb.SBDebugger.Destroy(debugger)


if __name__ == "__main__":
    try:
        main()
    except (EOFError, BrokenPipeError):
        pass
    except Exception as error:
        emit("error", text=str(error))
