import SwiftUI

struct TraceView: View {
    @ObservedObject var model: TraceModel
    @State private var showInput = false
    @State private var showOutput = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(.tint)
                Text(model.filename).fontWeight(.medium).truncationMode(.middle).lineLimit(1)
                Spacer(minLength: 0)
                if model.running {
                    Button("停止", role: .destructive) { model.stop() }
                }
            }
            if let first = model.frames.first {
                HStack(spacing: 6) {
                    Text("L\(first.line)").fontWeight(.bold).foregroundStyle(.orange)
                    Text(first.name).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(model.history.live && model.running ? "现场" : "回看").foregroundStyle(.secondary)
                }
                .font(.system(.body, design: .monospaced))
            }
            if !model.running {
                DisclosureGroup("标准输入", isExpanded: $showInput) {
                    TextEditor(text: $model.initialInput).font(.system(.body, design: .monospaced))
                        .frame(height: 62).border(.separator)
                }
                Button {
                    model.start()
                } label: {
                    Label(model.history.steps.isEmpty ? "开始推演" : "重新推演", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.regular)
            } else if !model.frames.isEmpty {
                controls
            }
            if !model.history.steps.isEmpty { history }
            if !model.status.isEmpty {
                ScrollView {
                    Text(model.status).frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }.frame(maxHeight: model.status.count < 24 ? 32 : 108)
            }
            if model.running && !model.frames.isEmpty && !model.eof {
                HStack(spacing: 4) {
                    TextField("标准输入", text: $model.input).onSubmit { model.submit(end: false) }
                    Button { model.submit(end: false) } label: { Image(systemName: "return") }.help("发送一行")
                    Button("EOF") { model.submit(end: true) }.help("结束输入")
                }.disabled(!model.history.live)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    if let frame = model.frame {
                        stack
                        variables(frame)
                    } else if !model.running {
                        Label("保存 C++ 文件后开始", systemImage: "doc.text")
                        Text("停在 main 的第一处可执行位置。使用「进入」跟随函数调用。")
                            .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
                    }
                    if !model.output.isEmpty {
                        Divider()
                        DisclosureGroup("程序输出 · 累计", isExpanded: $showOutput) {
                            Text(model.output).font(.system(.body, design: .monospaced))
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10).font(.system(size: 12)).controlSize(.small)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var controls: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Button("下一步") { model.step() }.buttonStyle(.borderedProminent).help("执行当前行，跳过函数内部")
                Button("进入") { model.step("into") }.help("进入调用")
                Button("跳出") { model.step("out") }.disabled(model.frames.count == 1)
            }.disabled(!model.canStep || model.playing)
            HStack {
                Button { model.playing ? model.pause() : model.play() } label: {
                    Label(model.playing ? "暂停" : "播放", systemImage: model.playing ? "pause.fill" : "play.fill")
                }.disabled(!model.playing && !model.canStep)
                Spacer()
                Picker("速度", selection: $model.speed) {
                    ForEach([0.5, 1, 2, 4], id: \.self) { rate in
                        Text(String(format: "%g×", rate)).tag(rate)
                    }
                }.labelsHidden().frame(width: 66)
            }
        }
    }

    private var history: some View {
        let log = model.history
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Button { model.seek(log.index - 1) } label: { Image(systemName: "chevron.left") }
                    .disabled(log.index == 0).help("上一步")
                Text("\(log.discarded + log.index + 1) / \(log.discarded + log.steps.count)")
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                Button { model.seek(log.index + 1) } label: { Image(systemName: "chevron.right") }
                    .disabled(log.live).help("下一条记录")
                Spacer(minLength: 0)
                Button(model.running ? "回到现场" : "最新") { model.seek(log.steps.count - 1) }.disabled(log.live)
            }.disabled(model.busy)
            if log.discarded > 0 { Text("保留最近 \(log.steps.count) 步").foregroundStyle(.secondary) }
        }
    }

    private var stack: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("调用栈").fontWeight(.semibold).foregroundStyle(.secondary)
            ForEach(Array(model.frames.enumerated()), id: \.offset) { index, frame in
                Button { model.selected = index } label: {
                    HStack(spacing: 5) {
                        Image(systemName: index == 0 ? "arrowtriangle.right.fill" : "arrow.turn.down.right")
                            .font(.system(size: 9))
                        Text(frame.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text("L\(frame.line)").foregroundStyle(.secondary)
                    }.padding(4)
                        .background(model.selected == index ? Color.accentColor.opacity(0.15) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5))
                }.buttonStyle(.plain).help(frame.name)
            }
            if model.history.current?.truncated == true { Text("更深栈帧未采集") }
            Divider()
        }
    }

    private func variables(_ frame: Frame) -> some View {
        let arrays = frame.variables.filter { $0.grid != nil }
        let scalars = frame.variables.filter { $0.grid == nil }
        return VStack(alignment: .leading, spacing: 8) {
            if !scalars.isEmpty {
                Text("变量").fontWeight(.semibold).foregroundStyle(.secondary)
                ForEach(scalars, id: \.key) { item in
                    HStack(spacing: 6) {
                        Text(item.name).bold()
                        Text(item.type).foregroundStyle(.secondary).font(.caption).lineLimit(1)
                        Spacer(minLength: 0)
                        cell(item.value, old: model.previous(item)?.value)
                    }.help("\(item.type) \(item.name)")
                }
            }
            if !arrays.isEmpty {
                Divider()
                Text("数组").fontWeight(.semibold).foregroundStyle(.secondary)
                ForEach(arrays.filter { model.pinned.contains($0.key) } +
                        arrays.filter { !model.pinned.contains($0.key) }, id: \.key) { item in
                    if let grid = item.grid { array(item, grid) }
                }
            }
            if frame.variables.isEmpty { Text("暂无可见变量").foregroundStyle(.secondary) }
            if frame.limited == true { Text("已达本步采集上限") }
        }
    }

    private func cell(_ value: String?, old: String?) -> some View {
        let changed = value != nil && old != nil && value != old
        return Text(value ?? "不可用").font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(value == nil ? Color.secondary : Color.primary)
            .lineLimit(1).padding(.horizontal, 3).padding(.vertical, 2)
            .background(changed ? Color.orange.opacity(0.32) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
            .help(value ?? "不可用")
    }

    private func array(_ item: Variable, _ page: ArrayPage) -> some View {
        let previous = model.previous(item)?.grid
        let folded = model.folded.contains(item.key)
        let pinned = model.pinned.contains(item.key)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Button {
                    if folded { model.folded.remove(item.key) } else { model.folded.insert(item.key) }
                } label: {
                    Image(systemName: folded ? "chevron.right" : "chevron.down")
                    Text(item.name).bold()
                    Text(item.type).foregroundStyle(.secondary).lineLimit(1)
                }.buttonStyle(.plain)
                Spacer(minLength: 0)
                Button {
                    if pinned { model.pinned.remove(item.key) } else { model.pinned.insert(item.key) }
                } label: { Image(systemName: pinned ? "pin.fill" : "pin") }.buttonStyle(.plain).help("置顶")
            }
            if !folded {
                if page.matrix {
                    matrix(page, previous: previous)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 4) {
                        ForEach(Array((page.cells.first ?? []).enumerated()), id: \.offset) { column, value in
                            VStack(spacing: 1) {
                                Text("[\(page.col + column)]").font(.caption).foregroundStyle(.secondary)
                                cell(value, old: previous?.value(0, page.col + column))
                            }.frame(maxWidth: .infinity).padding(.vertical, 3)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                        }
                    }
                }
                if page.rows > 4 { pager(item, page, rows: true) }
                if page.cols > (page.matrix ? 4 : 12) { pager(item, page, rows: false) }
            }
        }
    }

    private func matrix(_ page: ArrayPage, previous: ArrayPage?) -> some View {
        ScrollView(.horizontal) {
            Grid(horizontalSpacing: 3, verticalSpacing: 3) {
                GridRow {
                    Text(" ")
                    ForEach(0..<(page.cells.first?.count ?? 0), id: \.self) { column in
                        Text("\(page.col + column)").foregroundStyle(.secondary)
                    }
                }
                ForEach(Array(page.cells.enumerated()), id: \.offset) { index, row in
                    GridRow {
                        Text("\(page.row + index)").foregroundStyle(.secondary)
                        ForEach(Array(row.enumerated()), id: \.offset) { column, value in
                            cell(value, old: previous?.value(page.row + index, page.col + column))
                                .frame(minWidth: 36).background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }
            }
        }
    }

    private func pager(_ item: Variable, _ grid: ArrayPage, rows: Bool) -> some View {
        let start = rows ? grid.row : grid.col
        let count = rows ? grid.rows : grid.cols
        let stride = grid.matrix ? 4 : 12
        func move(_ delta: Int) {
            model.page(item, row: grid.row + (rows ? delta : 0), col: grid.col + (rows ? 0 : delta))
        }
        return HStack {
            Text("\(rows ? "行" : "列") \(start)…\(min(count, start + stride) - 1) / \(count)")
                .foregroundStyle(.secondary).font(.caption)
            Spacer(minLength: 0)
            if model.running && model.history.live {
                Button("‹") { move(-stride) }.disabled(start == 0)
                Button("›") { move(stride) }.disabled(start + stride >= count)
            } else { Text("其余未采集").font(.caption) }
        }.disabled(!model.canStep || model.playing)
    }
}
