import SwiftUI
import AVKit

// MARK: - Cover (nie ein falsches: Ergebnis zählt nur, wenn noch derselbe Song gemeint ist)

struct HDCover: View {
    let track: Track?
    var corner: CGFloat = 18
    /// Zielgröße in Pixeln (kleine Anzeigen bekommen eine verkleinerte Fassung → flüssiges Scrollen)
    var px: CGFloat = 1000
    @EnvironmentObject var library: Library
    @State private var image: UIImage?
    @State private var shownID: String?

    var body: some View {
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay {
                ZStack {
                    CoverImage(url: track?.cover, size: nil, corner: 0)
                    if let image, shownID == track?.id {
                        Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .animation(.easeOut(duration: 0.25), value: shownID)
            .task(id: track?.id) {
                guard let t = track else { image = nil; shownID = nil; return }
                let id = t.id
                let img = await ArtStore.shared.thumb(for: t, px: px, allowNetwork: library.pcOnline)
                guard !Task.isCancelled, track?.id == id else { return }
                image = img
                shownID = img == nil ? nil : id
            }
    }
}

/// Großes, unscharfes Cover als Hintergrund (wie Apple Music)
struct CoverBackdrop: View {
    let track: Track?
    @State private var image: UIImage?
    @State private var shownID: String?

    var body: some View {
        // Wichtig: Das Bild liegt als Overlay auf einer Fläche – so bestimmt es NICHT die Größe
        // (sonst wird der Player breiter als der Bildschirm und man sieht nur die linke Hälfte)
        Color.black
            .overlay {
                if let image, shownID == track?.id {
                    // winziges Bild (96 px) unscharf hochgezogen: sieht gleich aus, kostet beim Scrollen fast nichts
                    Image(uiImage: image).resizable().scaledToFill()
                        .blur(radius: 40, opaque: true)
                        .saturation(1.5)
                        .opacity(0.8)
                        .transition(.opacity)
                }
            }
            .overlay {
                LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.35), .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
            }
            .clipped()
            .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.7), value: shownID)
        .task(id: track?.id) {
            guard let t = track else { image = nil; shownID = nil; return }
            let id = t.id
            let img = await ArtStore.shared.thumb(for: t, px: 96, allowNetwork: false)
            guard !Task.isCancelled, track?.id == id else { return }
            image = img
            shownID = id
        }
    }
}

/// AirPlay / AirPods-Auswahl (System-Knopf)
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = UIColor.white.withAlphaComponent(0.55)
        v.activeTintColor = UIColor(red: 0.66, green: 0.45, blue: 1, alpha: 1)
        v.prioritizesVideoDevices = false
        return v
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// Dünner Fortschrittsbalken wie bei Apple Music (wird beim Ziehen dicker)
struct ScrubBar: View {
    let time: Double
    let duration: Double
    var onSeek: (Double) -> Void
    @State private var drag: Double?

    var body: some View {
        let shown = drag ?? time
        VStack(spacing: 6) {
            GeometryReader { g in
                let p = duration > 0 ? min(1, max(0, shown / duration)) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.2))
                    Capsule().fill(Color.white.opacity(drag != nil ? 1 : 0.85)).frame(width: max(0, g.size.width * p))
                }
                .frame(height: drag != nil ? 12 : 6)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in drag = min(1, max(0, v.location.x / max(g.size.width, 1))) * duration }
                    .onEnded { _ in if let d = drag { onSeek(d) }; drag = nil })
                .animation(.spring(response: 0.3, dampingFraction: 0.7), value: drag != nil)
            }
            .frame(height: 20)
            HStack {
                Text(formatTime(shown))
                Spacer()
                Text("-" + formatTime(max(0, duration - shown)))
            }
            .font(.caption2.monospacedDigit().weight(.semibold))
            .foregroundStyle(.white.opacity(drag != nil ? 0.9 : 0.5))
        }
    }
}

// MARK: - Großer Player

struct PlayerView: View {
    enum Mode: Int { case cover, lyrics, mp3 }
    @EnvironmentObject var player: Player
    @EnvironmentObject var lyrics: Lyrics
    @EnvironmentObject var library: Library
    @AppStorage("playerMode") private var modeRaw = 0
    @State private var showFx = false

    private var mode: Mode { Mode(rawValue: modeRaw) ?? .cover }

    var body: some View {
        GeometryReader { geo in
            let side = max(120, min(geo.size.width - 72, geo.size.height * 0.4, 330))
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    Capsule().fill(Color.white.opacity(0.3)).frame(width: 36, height: 5).padding(.top, 8)
                    switch mode {
                    case .cover:
                        Spacer(minLength: 12)
                        HDCover(track: player.current, corner: 14)
                            .frame(width: side, height: side)
                            .shadow(color: .black.opacity(0.45), radius: 26, y: 16)
                            .scaleEffect(player.isPlaying ? 1 : 0.86)
                            .animation(.spring(response: 0.55, dampingFraction: 0.72), value: player.isPlaying)
                        Spacer(minLength: 12)
                        titleRow
                    case .lyrics:
                        compactHeader.padding(.top, 14)
                        LyricsGlowView().frame(maxHeight: .infinity)
                    case .mp3:
                        compactHeader.padding(.top, 14)
                        Spacer(minLength: 8)
                        LCDLyricsView()
                        Spacer(minLength: 8)
                    }
                    ScrubBar(time: player.time, duration: player.duration) { player.seek(to: $0) }
                        .padding(.top, 14)
                    controls.padding(.vertical, 14)
                    bottomRow.padding(.bottom, 6)
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 12)
            }
            // fest auf die Bildschirmgröße – nichts darf breiter werden
            .frame(width: geo.size.width, height: geo.size.height)
            .foregroundStyle(.white)
        }
        .background { CoverBackdrop(track: player.current) }
        .task(id: player.current?.id) { await lyrics.load(player.current) }
        .sheet(isPresented: $showFx) {
            FxSheet()
                .presentationDetents([.height(550)])
                .presentationBackground(.ultraThinMaterial)
                .presentationCornerRadius(32)
        }
    }

    /// Speed / Bass / Hall – gut sichtbar als Knopf mit Text
    private var fxButton: some View {
        Button { showFx = true } label: {
            HStack(spacing: 5) {
                Image(systemName: "slider.horizontal.3")
                Text("Sound")
            }
            .font(.system(size: 14, weight: .bold))
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(player.currentFx.label.isEmpty ? Color.white.opacity(0.16) : Color.purple.opacity(0.85), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Speed, Bass und Hall einstellen")
    }

    private var titleRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(player.current?.title ?? "Nichts läuft")
                    .font(.system(size: 21, weight: .bold)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(player.current?.artist ?? "").lineLimit(1)
                    let fx = player.currentFx.label
                    if !fx.isEmpty {
                        Text(fx).font(.caption2.weight(.heavy)).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.white.opacity(0.18), in: Capsule()).lineLimit(1)
                    }
                }
                .font(.system(size: 17))
                .foregroundStyle(.white.opacity(0.6))
            }
            Spacer(minLength: 0)
            fxButton
        }
    }

    private var compactHeader: some View {
        HStack(spacing: 12) {
            HDCover(track: player.current, corner: 8, px: 170).frame(width: 52, height: 52)
                .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(player.current?.title ?? "").font(.headline).lineLimit(1)
                Text(player.current?.artist ?? "").font(.subheadline).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            }
            Spacer(minLength: 0)
            fxButton
        }
    }

    private var controls: some View {
        HStack {
            Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { player.cycleShuffle() } } label: {
                Image(systemName: "shuffle").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(player.shuffle ? Color.white : .white.opacity(0.45))
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(player.shuffle ? 0.2 : 0), in: Circle())
                    .overlay(alignment: .topTrailing) {
                        if player.shuffle && player.shuffleMain {
                            Text("M").font(.system(size: 9, weight: .black)).foregroundStyle(.black)
                                .frame(width: 14, height: 14).background(Color.purple.mix(with: .white, by: 0.3), in: Circle())
                                .offset(x: 3, y: -3).transition(.scale.combined(with: .opacity))
                        }
                    }
            }
            .accessibilityLabel(player.shuffle ? (player.shuffleMain ? "Zufall: nur Main" : "Zufall: alle") : "Zufall aus")
            Spacer()
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.system(size: 30)) }
            Spacer()
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 42))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 64, height: 64)
            }
            Spacer()
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.system(size: 30)) }
            Spacer()
            Button {
                player.repeatMode = Player.Repeat(rawValue: (player.repeatMode.rawValue + 1) % 3) ?? .off
            } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(player.repeatMode == .off ? .white.opacity(0.45) : Color.white)
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(player.repeatMode == .off ? 0 : 0.2), in: Circle())
            }
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .light), trigger: player.isPlaying)
    }

    private var bottomRow: some View {
        HStack {
            modeButton(.lyrics, "quote.bubble.fill", "quote.bubble")
            Spacer()
            modeButton(.mp3, "ipod", "ipod")
            Spacer()
            RoutePicker().frame(width: 30, height: 30)
            Spacer()
            Button { player.spatial.toggle() } label: {
                Image(systemName: "airpods.pro")
                    .symbolEffect(.bounce, value: player.spatial)
                    .foregroundStyle(player.spatial ? Color.white : .white.opacity(0.45))
                    .frame(width: 34, height: 34)
                    .background(Color.white.opacity(player.spatial ? 0.2 : 0), in: Circle())
            }
            Spacer()
            mp3Menu
            Spacer()
            Menu {
                Button("Aus") { player.setSleep(.off) }
                Button("15 Minuten") { player.setSleep(.minutes(15)) }
                Button("30 Minuten") { player.setSleep(.minutes(30)) }
                Button("60 Minuten") { player.setSleep(.minutes(60)) }
                Button("Nach diesem Song") { player.setSleep(.endOfSong) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "moon.zzz.fill")
                    if let end = player.sleepEnds { Text(end, style: .timer).monospacedDigit().font(.caption2.weight(.bold)) }
                }
                .foregroundStyle(player.sleep == .off ? .white.opacity(0.45) : Color.white)
                .frame(minWidth: 34, minHeight: 34)
            }
        }
        .font(.system(size: 18))
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
    }

    /// Song als MP3 – genau so, wie er gerade klingt (Tempo, Bass, Hall, Boost); der PC rechnet, danach Teilen/Sichern
    private var mp3Menu: some View {
        Menu {
            Section("Als MP3 – genau so, wie du es hörst") {
                Button { player.exportMP3(seconds: 0) } label: { Label("Ganzer Song", systemImage: "music.note") }
                Button { player.exportMP3(seconds: 30) } label: { Label("30 Sekunden ab \(formatTime(player.time))", systemImage: "30.circle") }
                Button { player.exportMP3(seconds: 15) } label: { Label("15 Sekunden ab \(formatTime(player.time))", systemImage: "15.circle") }
            }
        } label: {
            Group {
                if player.exporting != nil { ProgressView().tint(.white) }
                else { Image(systemName: "arrow.down.circle") }
            }
            .foregroundStyle(player.exporting != nil ? Color.white : .white.opacity(0.45))
            .frame(width: 34, height: 34)
            .background(Color.white.opacity(player.exporting != nil ? 0.2 : 0), in: Circle())
        }
        .disabled(player.exporting != nil || player.current == nil)
        .accessibilityLabel(player.exporting != nil ? "MP3 wird gerechnet" : "Als MP3 herunterladen")
        .sheet(item: $player.exported) { f in
            ActivityView(items: [f.url]).presentationDetents([.medium, .large]).ignoresSafeArea()
        }
    }

    private func modeButton(_ m: Mode, _ on: String, _ off: String) -> some View {
        Button { withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { modeRaw = mode == m ? 0 : m.rawValue } } label: {
            Image(systemName: mode == m ? on : off)
                .foregroundStyle(mode == m ? Color.white : .white.opacity(0.45))
                .frame(width: 34, height: 34)
                .background(Color.white.opacity(mode == m ? 0.2 : 0), in: Circle())
        }
    }
}

// MARK: - Effekte (Tempo / Bass / Hall)

struct FxSheet: View {
    @EnvironmentObject var player: Player
    @EnvironmentObject var library: Library
    @State private var rate: Double = 1
    @State private var bass: Double = 0
    @State private var reverb = false

    private struct Preset: Identifiable { let id: String; let icon: String; let rate: Double; let bass: Double; let reverb: Bool }
    private let presets = [
        Preset(id: "Normal", icon: "circle", rate: 1, bass: 0, reverb: false),
        Preset(id: "Sped up", icon: "hare.fill", rate: 1.15, bass: 0, reverb: false),
        Preset(id: "Nightcore", icon: "bolt.fill", rate: 1.3, bass: 0, reverb: false),
        Preset(id: "Slowed", icon: "tortoise.fill", rate: 0.85, bass: 0, reverb: true),
        Preset(id: "Bass", icon: "speaker.wave.3.fill", rate: 1, bass: 50, reverb: false)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .firstTextBaseline) {
                Text("Sound").font(.title2.bold())
                Spacer()
                if let t = player.current { Text(t.title).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(presets) { p in
                        let on = abs(rate - p.rate) < 0.001 && abs(bass - p.bass) < 0.5 && reverb == p.reverb
                        Button {
                            rate = p.rate; bass = p.bass; reverb = p.reverb; apply()
                        } label: {
                            Label(p.id, systemImage: p.icon)
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14).padding(.vertical, 10)
                                .background(on ? Color.purple : Color.white.opacity(0.1), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            sliderRow("Tempo", "gauge.with.dots.needle.67percent", String(format: "%.2f×", rate)) {
                Slider(value: $rate, in: 0.7...2, step: 0.05) { e in if !e { apply() } }
            }
            sliderRow("Bass", "speaker.wave.3.fill", bass > 0 ? "\(Int(bass)) %" : "aus") {
                Slider(value: $bass, in: 0...100, step: 5) { e in if !e { apply() } }
            }
            Toggle(isOn: Binding(get: { reverb }, set: { reverb = $0; apply() })) {
                Label("Hall", systemImage: "waveform.path").font(.subheadline.weight(.semibold))
            }
            // Lautstärke über 100 % (wie am PC bis 300 %): sofort hörbar, steckt auch in der MP3
            sliderRow("Lautstärke", "speaker.wave.2.fill", player.boost > 100.5 ? "Boost \(Int(player.boost.rounded())) %" : "100 %") {
                Slider(value: $player.boost, in: 100...300, step: 10)
                    .tint(player.boost > 100.5 ? .orange : .purple)
            }
            Label(status, systemImage: statusIcon)
                .font(.footnote).foregroundStyle(.secondary)
        }
        .tint(.purple)
        .padding(24)
        .onAppear {
            let f = player.currentFx
            rate = f.rate ?? 1; bass = f.bass ?? 0; reverb = f.reverb ?? false
        }
    }

    private func sliderRow<S: View>(_ title: String, _ icon: String, _ value: String, @ViewBuilder slider: () -> S) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(title, systemImage: icon).font(.subheadline.weight(.semibold))
                Spacer()
                Text(value).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            slider()
        }
    }

    private var statusIcon: String {
        guard let t = player.current else { return "info.circle" }
        return library.pending[t.id] != nil ? "arrow.triangle.2.circlepath" : "checkmark.circle"
    }

    private var status: String {
        guard let t = player.current else { return "" }
        if library.pending[t.id] != nil {
            return library.pcOnline ? "Hörst du schon – der PC rechnet gerade den exakten Hub-Sound." : "Hörst du schon – der PC rechnet nach, sobald er an ist."
        }
        return player.reverbPending ? "Hall kommt mit der exakten Fassung vom PC." : "Gilt für diesen Song – auch am PC und fürs Edit."
    }

    private func apply() {
        player.setFx(Fx(rate: (rate * 100).rounded() / 100, bass: bass, reverb: reverb))
    }
}

// MARK: - Lyrics wie am PC (Glow, Unschärfe nach Abstand, Wörter leuchten nacheinander)

struct LyricsGlowView: View {
    @EnvironmentObject var player: Player
    @EnvironmentObject var lyrics: Lyrics

    var body: some View {
        let idx = player.lyricIndex ?? lyrics.index(at: player.time, rate: player.bakedRate)
        let nowMs = player.time * 1000 * player.bakedRate
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    if lyrics.lines.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Image(systemName: lyrics.loadingFor != nil ? "ellipsis" : "text.quote").font(.title)
                            Text(lyrics.loadingFor != nil ? "Lade Lyrics …" : (lyrics.plain ?? "Keine Lyrics für diesen Song"))
                                .font(.title3.weight(.semibold))
                        }
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.top, 120)
                    }
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { i, line in
                        let dist = Double(abs(i - (idx ?? -10)))
                        let isCur = i == idx
                        lineText(line, current: isCur, nowMs: nowMs)
                            .font(.system(size: 30, weight: .heavy))
                            .tracking(-0.5)
                            .lineSpacing(2)
                            .opacity(isCur ? 1 : max(0.16, 0.5 - dist * 0.08))
                            .blur(radius: isCur ? 0 : min(dist * 0.7, 2.4))
                            .scaleEffect(isCur ? 1.04 : 1, anchor: .leading)
                            .shadow(color: .white.opacity(isCur ? 0.4 : 0), radius: 14)
                            .animation(.spring(response: 0.7, dampingFraction: 0.78), value: isCur)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(i)
                            .onTapGesture { player.seek(to: line.ms / 1000 / max(player.bakedRate, 0.1)) }
                    }
                }
                .padding(.vertical, 140)
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.16),
                                         .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .onChange(of: idx) { _, n in
                if let n { withAnimation(.spring(response: 0.65, dampingFraction: 0.86)) { proxy.scrollTo(n, anchor: UnitPoint(x: 0, y: 0.38)) } }
            }
            .onAppear { if let n = idx { proxy.scrollTo(n, anchor: UnitPoint(x: 0, y: 0.38)) } }
        }
    }

    /// Aktuelle Zeile mit Wortzeiten: gesungene Wörter hell, kommende gedimmt
    private func lineText(_ line: LyricLine, current: Bool, nowMs: Double) -> Text {
        guard current, let words = line.words, !words.isEmpty else { return Text(line.text.isEmpty ? "♪" : line.text) }
        var out = Text("")
        for (k, w) in words.enumerated() {
            let sung = w.ms <= nowMs
            out = out + Text((k > 0 ? " " : "") + w.text).foregroundColor(sung ? .white : .white.opacity(0.4))
        }
        return out
    }
}

// MARK: - MP3-Lyrics-Modus: nur das iPod-Display aus dem Video
// Wortgruppen im Gesangsrhythmus (höchstens 3 Wörter pro Zeile, höchstens 3 Zeilen gleichzeitig): links der Auftakt,
// rechts das betonte Wort, ein drittes in der Mitte, dazwischen ein weißer Korridor.
// Gehaltene Töne oder Pausen → ein Wort allein. Jedes Wort erscheint genau bei seinem Einsatz; ist der Bildschirm voll,
// rückt alles eine Zeile nach oben. Nach jeder Lyrics-Zeile wird es leer. Gleiche Regeln wie am PC (src/lcd.js).

struct LCDLyricsView: View {
    @EnvironmentObject var player: Player
    @EnvironmentObject var lyrics: Lyrics
    @State private var anim = LCD.Anim()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !player.isPlaying)) { _ in
            let ms = player.now * 1000 * player.bakedRate
            let state: LCD.State = lyrics.lines.isEmpty
                ? .text((lyrics.loadingFor != nil ? "…" : (player.current?.title ?? "hub")).lowercased().split(separator: " ").map(String.init))
                : LCD.state(lyrics.lines, ms)
            Canvas { ctx, size in LCD.draw(&ctx, size, state, anim) }
        }
        .aspectRatio(4.0 / 3.0, contentMode: .fit)
        .shadow(color: Color(red: 0.63, green: 0.75, blue: 1).opacity(0.35), radius: 28)
    }
}

enum LCD {
    struct Word { let w: String; let s: Double; let e: Double }
    /// Zeile auf dem Display: Wortindex links/rechts; side 1 = einzeln rechts
    struct Row { let a: Int; let b: Int?; var c: Int? = nil; let right: Bool }
    enum State { case blank, kao, line(key: Int, words: [String], rows: [Row], shown: Int), text([String]) }
    final class Anim { var key = -1; var off: Double = 0; var t = Date() }
    static let kao = "つ_†"

    private static func syllables(_ w: String) -> Int {
        var n = 0, inV = false
        for ch in w.lowercased() { let v = "aeiouyäöü".contains(ch); if v && !inV { n += 1 }; inV = v }
        return max(1, n)
    }
    private static func gap(_ ms: Double, _ from: Double, _ next: Double?) -> State {
        if let next, next - from > 6500, ms > from + 2500, ms < next - 1000 { return .kao }
        return .blank
    }
    private static func timedWords(_ line: LyricLine, _ next: Double?) -> [Word] {
        if let w = line.words, !w.isEmpty {
            return w.enumerated().filter { !$0.element.text.trimmingCharacters(in: .whitespaces).isEmpty }.map { k, x in
                Word(w: x.text.lowercased(), s: x.ms, e: x.end ?? min(k + 1 < w.count ? w[k + 1].ms : x.ms + 600, x.ms + 900))
            }
        }
        let raw = line.text.split(separator: " ").map(String.init)
        guard !raw.isEmpty else { return [] }
        let syl = raw.map(syllables), total = Double(syl.reduce(0, +))
        let dur = min((next ?? line.ms + 6000) - line.ms, total * 260 + 300)
        var acc = 0.0, out: [Word] = []
        for (k, s) in syl.enumerated() {
            let st = line.ms + dur * acc / total; acc += Double(s)
            out.append(Word(w: raw[k].lowercased(), s: st, e: line.ms + dur * acc / total))
        }
        return out
    }
    /// Wortpaare im Rhythmus: zwei Wörter, die direkt aufeinander folgen (keine Pause, kein gehaltener Ton, nicht beide lang)
    static func pairRows(_ words: [Word]) -> [Row] {
        var rows: [Row] = [], i = 0
        while i < words.count {
            let a = words[i], b: Word? = i + 1 < words.count ? words[i + 1] : nil
            let held = a.e - a.s > 900
            if let b, !held, b.s - a.e <= 300, a.w.count + b.w.count <= 16, !(a.w.count >= 9 && b.w.count >= 9) {
                // drittes Wort dazu, wenn es direkt folgt und alle drei kurz genug sind
                if i + 2 < words.count {
                    let c = words[i + 2]
                    if b.e - b.s <= 900, c.s - b.e <= 300, a.w.count + b.w.count + c.w.count <= 15, max(a.w.count, b.w.count, c.w.count) <= 7 {
                        rows.append(Row(a: i, b: i + 1, c: i + 2, right: false)); i += 3; continue
                    }
                }
                rows.append(Row(a: i, b: i + 1, right: false)); i += 2; continue
            }
            let last = i == words.count - 1
            let closeEnd = last && words.count > 1 && a.s - words[i - 1].e < 300
            let prevLeftSingle = rows.last.map { $0.b == nil && !$0.right } ?? false
            rows.append(Row(a: i, b: nil, right: (held && last) || closeEnd || prevLeftSingle)); i += 1
        }
        return rows
    }

    /// Was steht gerade auf dem Display?
    static func state(_ lines: [LyricLine], _ ms: Double) -> State {
        guard !lines.isEmpty else { return .blank }
        var i = -1
        for (k, l) in lines.enumerated() { if l.ms <= ms + 30 { i = k } else { break } }
        if i < 0 { return lines[0].ms - ms > 6000 && ms > 1500 ? .kao : .blank }
        let next: Double? = i + 1 < lines.count ? lines[i + 1].ms : nil
        let words = timedWords(lines[i], next)
        guard let last = words.last else { return gap(ms, lines[i].ms, next) }
        let hold = min(next.map { $0 - 280 } ?? .infinity, last.e + 1800)
        if ms > hold { return gap(ms, last.e, next) }
        return .line(key: i, words: words.map { $0.w }, rows: pairRows(words), shown: words.filter { $0.s <= ms + 30 }.count)
    }

    private static func font(_ size: CGFloat) -> UIFont { UIFont(name: "HelveticaNeue-Medium", size: size) ?? .systemFont(ofSize: size, weight: .medium) }
    private static func width(_ s: String, _ f: UIFont) -> CGFloat { (s as NSString).size(withAttributes: [.font: f]).width }

    static func draw(_ ctx: inout GraphicsContext, _ size: CGSize, _ st: State, _ anim: Anim) {
        let W = size.width, H = size.height
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.03, green: 0.03, blue: 0.045)))
        let b = min(W, H) * 0.035, rect = CGRect(x: b, y: b, width: W - 2 * b, height: H - 2 * b)
        let screen = Path(roundedRect: rect, cornerRadius: max(2, b * 0.35))
        var c = ctx
        c.clip(to: screen)
        // Hintergrundbeleuchtung: hell in der Mitte, zum Rand bläulich dunkler
        c.fill(screen, with: .radialGradient(Gradient(colors: [Color(red: 0.957, green: 0.973, blue: 1), Color(red: 0.886, green: 0.918, blue: 0.984), Color(red: 0.725, green: 0.784, blue: 0.902)]),
                                             center: CGPoint(x: rect.minX + rect.width * 0.48, y: rect.minY + rect.height * 0.42),
                                             startRadius: rect.height * 0.1, endRadius: hypot(rect.width, rect.height) * 0.62))
        var scan = Path(), y = rect.minY
        while y < rect.maxY { scan.addRect(CGRect(x: rect.minX, y: y, width: rect.width, height: 0.5)); y += 1.5 }
        c.fill(scan, with: .color(Color(red: 0.27, green: 0.35, blue: 0.55).opacity(0.05)))
        var t = c
        t.addFilter(.blur(radius: 0.3))
        let ink = Color(red: 0.07, green: 0.08, blue: 0.11)
        let padX = rect.width * 0.08, padY = rect.height * 0.1

        var words: [String] = [], rows: [Row] = [], shown = 0, key = -2
        switch st {
        case .line(let k, let w, let r, let s): words = w; rows = r; shown = s; key = k
        case .text(let w): words = w; rows = pairRows(w.enumerated().map { Word(w: $1, s: Double($0) * 400, e: Double($0) * 400 + 300) }); shown = w.count
        case .kao: t.draw(Text(kao).font(.system(size: rect.height / 9, weight: .medium)).foregroundColor(ink), at: CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.46))
        case .blank: break
        }
        if !words.isEmpty {
            // Schriftgröße: ~4 Zeilen, das längste Paar braucht noch einen Korridor von 22 % der Breite
            var F = (rect.height / 6.4).rounded()
            var f = font(F)
            let need = rows.map { r -> CGFloat in
                if let b = r.b, let c = r.c { return width(words[r.a], f) + width(words[b], f) + width(words[c], f) + rect.width * 0.16 }
                return r.b.map { width(words[r.a], f) + width(words[$0], f) + rect.width * 0.22 } ?? width(words[r.a], f)
            }.max() ?? 1
            let fit = min(1, (rect.width - padX * 2) / max(1, need))
            if fit < 1 { F = (F * fit).rounded(.down); f = font(F) }
            let lh = F * 1.34, maxRows = min(3, max(1, Int((rect.height - padY * 2 + F * 0.3) / lh)))
            let curRow = shown > 0 ? (rows.firstIndex { $0.a == shown - 1 || $0.b == shown - 1 || $0.c == shown - 1 } ?? 0) : 0
            let target = Double(max(0, curRow + 1 - maxRows)), now = Date()
            if anim.key != key { anim.key = key; anim.off = target }
            anim.off += (target - anim.off) * min(1, now.timeIntervalSince(anim.t) * 10); anim.t = now
            func put(_ k: Int, right: Bool, _ y: CGFloat) {
                guard k < shown else { return }
                let x = right ? rect.maxX - padX - width(words[k], f) : rect.minX + padX
                t.draw(Text(words[k]).font(.custom("HelveticaNeue-Medium", size: F)).foregroundColor(ink), at: CGPoint(x: x, y: y + F * 0.22), anchor: .bottomLeading)
            }
            for (ri, r) in rows.enumerated() {
                let y = rect.minY + padY + F * 0.9 + (CGFloat(ri) - CGFloat(anim.off)) * lh
                if y < rect.minY - F || y > rect.maxY + F { continue }
                if let bi = r.b, let ci = r.c {
                    put(r.a, right: false, y); put(ci, right: true, y)
                    if bi < shown {
                        let le = rect.minX + padX + width(words[r.a], f), rs = rect.maxX - padX - width(words[ci], f)
                        t.draw(Text(words[bi]).font(.custom("HelveticaNeue-Medium", size: F)).foregroundColor(ink), at: CGPoint(x: (le + rs) / 2 - width(words[bi], f) / 2, y: y + F * 0.22), anchor: .bottomLeading)
                    }
                } else if let bi = r.b { put(r.a, right: false, y); put(bi, right: true, y) } else { put(r.a, right: r.right, y) }
            }
        }
        c.fill(screen, with: .linearGradient(Gradient(colors: [.white.opacity(0.10), .clear, Color(red: 0.16, green: 0.24, blue: 0.43).opacity(0.08)]),
                                             startPoint: CGPoint(x: 0, y: rect.minY), endPoint: CGPoint(x: 0, y: rect.maxY)))
    }
}

/// System-Teilen-Blatt (In Dateien sichern, AirDrop, WhatsApp, …)
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
