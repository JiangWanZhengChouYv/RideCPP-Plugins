import json
from pathlib import Path
import select
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]


class Driver(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="推演 test ")
        self.addCleanup(temp.cleanup)
        self.source = Path(temp.name) / "程序 sum.cpp"
        self.proc = subprocess.Popen(["/usr/bin/python3", "-Iu", str(ROOT / "driver.py")],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0)
        self.addCleanup(self.close)
        self.output = ""

    def close(self):
        self.proc.stdin.close()
        try:
            self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait()
            self.fail("debugger did not stop")
        self.proc.stdout.close()

    def send(self, **fields):
        self.proc.stdin.write(json.dumps(fields).encode() + b"\n")

    def start(self, source=None, **options):
        self.source.write_text(source or (ROOT / "tests/sum.cpp").read_text())
        config = dict(compiler="/usr/bin/clang++", standard="c++17", path=str(self.source))
        self.send(**{**config, **options})
        return self.read()

    def read(self):
        while select.select([self.proc.stdout], [], [], 15)[0]:
            line = self.proc.stdout.readline()
            self.assertTrue(line, "unexpected EOF")
            event = json.loads(line)
            if event["kind"] == "launch":
                continue
            if event["kind"] == "output":
                self.output += event["text"]
                continue
            return event
        self.fail("no event")

    def step(self, action="next", **fields):
        self.send(action=action, **fields)
        return self.read()

    def test_io_arrays_and_call(self):
        event = self.start()
        self.assertEqual(event["frames"][0]["line"], 7)
        self.assertNotIn("grid", event["frames"][0]["variables"][0])
        for _ in range(3):
            event = self.step()
        values = event["frames"][0]["variables"]
        self.assertEqual(values[0]["grid"]["cells"], [["2", "4", "6"]])
        self.assertEqual(values[1]["grid"]["cells"], [["1", "2"], ["3", "4"]])
        self.send(action="next")
        time.sleep(.1)
        self.send(action="input", text="3\n")
        event = self.read()
        for _ in range(8):
            if event["frames"][0]["line"] == 12:
                break
            event = self.step()
        frames = self.step("into")["frames"]
        self.assertTrue(frames[0]["name"].startswith("add"))
        self.assertEqual(frames[1]["line"], 12)
        self.assertEqual([v["value"] for v in frames[0]["variables"][:2]], ["3", "2"])
        self.assertEqual(len(self.step("out")["frames"]), 1)
        for _ in range(30):
            event = self.step()
            if event["kind"] == "exit":
                break
        self.assertEqual(event["kind"], "exit")
        self.assertEqual(self.output, "15\n")

    def test_recursion(self):
        event = self.start("""int sum(int n) {
    if (!n) return 0;
    return n + sum(n-1);
}
int main() {
    int result = sum(4);
    return result;
}
""")
        for _ in range(20):
            if len(event["frames"]) == 6:
                break
            event = self.step("into")
        frames = event["frames"][:-1]
        self.assertEqual(len(set(f["key"] for f in frames)), 5)
        self.assertEqual([f["variables"][0]["value"] for f in frames], list("01234"))

    def test_large_array(self):
        self.start("""int main() {
    int a[100000] = {};
    a[99999] = 123;
    return a[99999];
}
""")
        self.step()
        v = self.step()["frames"][0]["variables"][0]
        self.assertEqual(len(v["grid"]["cells"][0]), 12)
        last = self.step("page", key=v["key"], row=0, col=99996)
        self.assertEqual(last["frames"][0]["variables"][0]["grid"]["cells"][0][-1], "123")

    def test_cancel_blocked_step(self):
        self.start("""void spin() { while (true) {} }
int main() {
    spin();
}
""")
        self.send(action="next")
        time.sleep(.15)
        self.proc.stdin.close()
        self.assertEqual(self.proc.wait(timeout=3), 0)

    def test_external_change(self):
        self.start()
        self.source.write_text("int main() {}")
        self.assertIn("源码已改变", self.read()["text"])

    def test_eof_and_output_limit(self):
        self.start("""#include <cstdio>
int main() {
    int c = getchar();
    printf("%070000d", 1);
    return c == EOF ? 0 : 1;
}
""")
        self.send(action="eof")
        for _ in range(8):
            event = self.step()
            if event["kind"] == "exit":
                break
        self.assertIn("退出码 0", event["text"])
        self.assertIn("输出已截断", self.output)
        self.assertLess(len(self.output), 65600)

    def test_exception(self):
        self.start("""int main() {
    __builtin_trap();
}
""")
        self.assertEqual(self.step()["kind"], "error")

    def test_swap(self):
        self.start("""int main() {
    int a[2] = {1,2};
    int temp = a[0];
    a[0] = a[1];
    a[1] = temp;
    return 0;
}
""")
        for _ in range(4):
            event = self.step()
        self.assertEqual(event["frames"][0]["variables"][0]["grid"]["cells"], [["2", "1"]])

    def test_compile_error(self):
        self.assertIn("编译失败", self.start("int main( {")["text"])

    def test_missing_compiler(self):
        self.assertIn("找不到编译器", self.start(compiler="/not/a/compiler")["text"])


if __name__ == "__main__":
    unittest.main()
