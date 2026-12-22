import SwiftUI

struct EngineView: NSViewRepresentable {
  let engine: PlaybackEngine
  func makeNSView(context: Context) -> NSView {
    let host = NSView()
    host.wantsLayer = true
    return host
  }
  func updateNSView(_ host: NSView, context: Context) {
    guard engine.view.superview !== host else { return }
    host.subviews.forEach { $0.removeFromSuperview() }
    engine.view.frame = host.bounds
    engine.view.autoresizingMask = [.width, .height]
    host.addSubview(engine.view)
  }
}

struct PlayerView: View {
  let model: PlayerModel
  let close: () -> Void
  let next: (() -> Void)?
  @State private var controls = true
  @State private var hideTask: Task<Void, Never>?
  @State private var holding = false  // a menu, slider or button is in use
  @State private var scrubTime: Double?
  @FocusState private var focused: Bool

  private var visible: Bool { controls || !model.isPlaying || model.failure != nil || scrubTime != nil }

  var body: some View {
    ZStack {
      Color.black
      if let engine = model.engine { EngineView(engine: engine) }
      if model.isBuffering && model.failure == nil {
        ProgressView().controlSize(.large).tint(.white)
          .transition(.opacity.animation(.easeIn(duration: 0.2).delay(0.35)))
      }
      if let failure = model.failure { message(failure) }
      if visible {
        overlay.transition(.opacity)
      }
    }
    .contentShape(Rectangle())
    .ignoresSafeArea()
    .onContinuousHover { phase in
      if case .active = phase { wake() }
    }
    .onTapGesture(count: 2) { toggleFullScreen() }
    .onTapGesture { model.togglePlay(); wake() }
    .focusable()
    .focusEffectDisabled()
    .focused($focused)
    .onAppear { focused = true; wake() }
    .onDisappear { NSCursor.setHiddenUntilMouseMoves(false) }
    .onKeyPress(.space) { model.togglePlay(); wake(); return .handled }
    .onKeyPress(.leftArrow, phases: [.down, .repeat]) { _ in model.skip(-10); wake(); return .handled }
    .onKeyPress(.rightArrow, phases: [.down, .repeat]) { _ in model.skip(10); wake(); return .handled }
    .onKeyPress(.upArrow, phases: [.down, .repeat]) { _ in model.volume = min(1, model.volume + 0.05); wake(); return .handled }
    .onKeyPress(.downArrow, phases: [.down, .repeat]) { _ in model.volume = max(0, model.volume - 0.05); wake(); return .handled }
    .onKeyPress(.escape) { leave(); return .handled }
    .onKeyPress(characters: .init(charactersIn: "fFmMzZ")) { press in
      switch press.characters.lowercased() {
      case "f": toggleFullScreen()
      case "m": model.toggleMute(); wake()
      default: model.fills.toggle(); wake()
      }
      return .handled
    }
    .animation(.easeInOut(duration: 0.25), value: visible)
    .animation(.default, value: model.isBuffering)
  }

  private func wake() {
    controls = true
    hideTask?.cancel()
    hideTask = Task {
      try? await Task.sleep(for: .seconds(2.5))
      guard !Task.isCancelled, !holding, model.isPlaying else { return }
      controls = false
      NSCursor.setHiddenUntilMouseMoves(true)
    }
  }
  private func toggleFullScreen() { NSApp.keyWindow?.toggleFullScreen(nil) }
  private func leave() {
    if let window = NSApp.keyWindow, window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) } else { close() }
  }

  private func message(_ text: String) -> some View {
    VStack(spacing: 14) {
      Image(systemName: "exclamationmark.triangle").font(.system(size: 34, weight: .light))
      Text("无法播放").font(.title2.weight(.semibold))
      Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
      Button("返回片库", action: close).buttonStyle(WhitePill())
    }
    .frame(maxWidth: 420)
  }

  private var overlay: some View {
    VStack(spacing: 0) {
      HStack {
        Button(action: close) { Image(systemName: "chevron.left").frame(width: 24, height: 24) }
          .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large).help("返回片库 (Esc)")
        Spacer()
        if model.failure == nil {
          VolumeControl(model: model).onHover { holding = $0 }
        }
      }
      .padding(.top, 44).padding(.horizontal, 28)
      Spacer()
      if model.failure == nil { bottom }
    }
    .background {
      if model.failure == nil {
        VStack {
          LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom).frame(height: 150)
          Spacer()
          LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom).frame(height: 260)
        }
        .allowsHitTesting(false)
      }
    }
    .environment(\.colorScheme, .dark)
  }

  private var bottom: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(alignment: .bottom) {
        VStack(alignment: .leading, spacing: 4) {
          Text(model.title).font(.title2.weight(.semibold)).lineLimit(1)
          Text(model.subtitle).font(.callout).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
        }
        Spacer(minLength: 24)
        transport
      }
      PositionBar(model: model, scrubTime: $scrubTime)
    }
    .padding(.horizontal, 32).padding(.bottom, 26)
    .onTapGesture {}  // Clicks between controls are not play/pause.
  }

  private var transport: some View {
    GlassEffectContainer(spacing: 12) {
      HStack(spacing: 12) {
        round("gobackward.10", "后退 10 秒 (←)") { model.skip(-10) }
        round(model.hasEnded ? "arrow.counterclockwise" : model.isPlaying ? "pause.fill" : "play.fill", "播放或暂停 (空格)", size: 22) {
          model.togglePlay()
        }
        round("goforward.10", "前进 10 秒 (→)") { model.skip(10) }
        if let next { round("forward.end.fill", "下一部", action: next) }
        Menu {
          Picker("播放速度", selection: Bindable(model).speed) {
            ForEach([0.5, 0.75, 1, 1.25, 1.5, 2] as [Float], id: \.self) { value in
              Text(value == 1 ? "正常" : "\(value.formatted()) 倍").tag(value)
            }
          }.pickerStyle(.inline)
          Toggle("填满屏幕 (Z)", isOn: Bindable(model).fills)
        } label: {
          Image(systemName: "ellipsis").font(.system(size: 16, weight: .medium)).frame(width: 26, height: 26)
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
        .help("速度与画面")
        round("arrow.up.left.and.arrow.down.right", "全屏 (F)") { toggleFullScreen() }
      }
    }
    .onHover { holding = $0 }
  }
  private func round(_ symbol: String, _ help: String, size: CGFloat = 16, action: @escaping () -> Void) -> some View {
    Button { action(); wake() } label: {
      Image(systemName: symbol).font(.system(size: size, weight: .medium)).contentTransition(.symbolEffect(.replace))
        .frame(width: size > 20 ? 36 : 26, height: size > 20 ? 36 : 26)
    }
    .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large).help(help).focusable(false)
  }
}

private struct VolumeControl: View {
  let model: PlayerModel
  var body: some View {
    HStack(spacing: 10) {
      Button { model.toggleMute() } label: {
        Image(systemName: model.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 22)
      }
      .buttonStyle(.plain).help("静音 (M)")
      Slider(value: Binding(get: { Double(model.volume) }, set: { model.volume = Float($0) })).frame(width: 96).controlSize(.small)
    }
    .padding(.horizontal, 14).frame(height: 38).glassEffect(.regular.interactive(), in: .capsule).focusable(false)
  }
}

/// The position slider, with a picture of where a drag would land.
struct PositionBar: View {
  let model: PlayerModel
  @Binding var scrubTime: Double?
  @State private var hover: Double?

  var body: some View {
    // Redraws only while the controls are on screen.
    TimelineView(.periodic(from: .now, by: model.isPlaying ? 0.25 : 1)) { _ in
      let time = scrubTime ?? model.time
      HStack(spacing: 14) {
        Text(Self.clock(time)).frame(width: 58, alignment: .trailing)
        GeometryReader { area in bar(area.size.width, time) }.frame(height: 26)
        Text("−" + Self.clock(max(0, model.duration - time))).frame(width: 58, alignment: .leading)
      }
      .font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(.white.opacity(0.85))
    }
  }

  private func bar(_ width: CGFloat, _ time: Double) -> some View {
    let length = max(model.duration, 0.1), active = scrubTime != nil || hover != nil
    let x = width * min(1, max(0, time / length))
    return ZStack(alignment: .leading) {
      Capsule().fill(.white.opacity(0.22)).frame(height: active ? 9 : 5)
      Capsule().fill(.white).frame(width: max(5, x), height: active ? 9 : 5)
      if active {
        Capsule().fill(.white).frame(width: 26, height: 17).shadow(radius: 4, y: 1).offset(x: min(max(0, x - 13), width - 26))
      }
    }
    .frame(maxHeight: .infinity)
    .contentShape(Rectangle())
    .overlay(alignment: .topLeading) {
      if let shown = scrubTime ?? hover { bubble(shown, width: width) }
    }
    .gesture(
      DragGesture(minimumDistance: 0)
        .onChanged { drag in
          let target = min(max(0, drag.location.x / width), 1) * length
          scrubTime = target
          if model.scrub.isAvailable { model.scrub.show(target) } else { model.seek(target) }
        }
        .onEnded { _ in
          // Without pictures to show, dragging has already moved the film.
          if let scrubTime, model.scrub.isAvailable { model.seek(scrubTime) }
          scrubTime = nil
        }
    )
    .onContinuousHover { phase in
      if case .active(let point) = phase {
        hover = min(max(0, point.x / width), 1) * length
        model.scrub.show(hover!)
      } else {
        hover = nil
      }
    }
    .animation(.snappy(duration: 0.18), value: active)
    .accessibilityElement().accessibilityLabel("进度").accessibilityValue(Self.clock(time))
    .accessibilityAdjustableAction { model.skip($0 == .increment ? 10 : -10) }
  }

  private func bubble(_ time: Double, width: CGFloat) -> some View {
    let picture = model.scrub.isAvailable ? model.scrub.image : nil
    let size: CGFloat = picture == nil ? 72 : 208
    return VStack(spacing: 6) {
      if let picture {
        Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill).frame(width: size - 12, height: (size - 12) * 9 / 16)
          .clipShape(.rect(cornerRadius: 10))
      }
      Text(Self.clock(time)).font(.system(size: 12, weight: .semibold)).monospacedDigit()
    }
    .padding(6).frame(width: size)
    .glassEffect(.regular, in: .rect(cornerRadius: 16))
    .alignmentGuide(.top) { $0.height + 10 }
    .offset(x: min(max(0, width * time / max(model.duration, 0.1) - size / 2), width - size))
    .allowsHitTesting(false)
  }

  static func clock(_ seconds: Double) -> String {
    let n = Int(max(0, seconds.isFinite ? seconds : 0))
    return n >= 3600 ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) : String(format: "%d:%02d", n / 60, n % 60)
  }
}
