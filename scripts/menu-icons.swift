// 메뉴 막대 제목 (swiftbar/sleepguard.5s.sh) 의 그림을 만든다. 모양을 바꿀 때만 손으로 돌리고, 메뉴는 만들어 둔 결과만 읽는다.
//
//   swift scripts/menu-icons.swift > swiftbar/.menu-icons.sh
//
// 커피잔 · 달의 오른쪽 아래에 작은 배지를 하나 겹친 그림이다 (SF Symbol 에 없는 조합이라 그린다).
// 빨간 동그라미 (문제 · 안 본 지적) 는 둘레를, 화살표 (새 버전 · 도는 중) 는 제 모양의 윤곽만 투명하게 파내 구분한다.
// 커피잔 · 달의 크기 · 색 · 세로 자리는 SwiftBar 가 문구 안의 심볼 (":cup.and.saucer.fill: | sfcolor=orange" · ":moon.zzz: | sfcolor=gray") 로 그리던 것과 같다.
// 그림은 모두 폭이 같아, 상태가 바뀌어도 커피잔 · 달과 옆 항목이 움직이지 않는다.
// 결과 파일의 이름이 점으로 시작하는 이유: SwiftBar 는 플러그인 폴더의 보이는 파일을 모두 플러그인으로 실행한다.

import AppKit

struct Mark {
    let name: String
    let symbol: String
    let color: NSColor
    let rise: CGFloat     // 문구 안의 심볼과 세로 자리를 맞추려고 가운데에서 올리는 거리
    let badgeX: CGFloat   // 빨간 동그라미의 왼쪽
}

let symbolSize = NSFont.menuBarFont(ofSize: 0).pointSize
let canvasWidth: CGFloat = 22
let canvasHeight: CGFloat = 22
let badgeDiameter: CGFloat = 11
let badgeY: CGFloat = 1
let badgeMargin: CGFloat = 1.25   // 빨간 배지 둘레에 투명하게 파내는 폭
let maxCount = 9
let arrowSize: CGFloat = 9.5
let arrowX: CGFloat = 16.25   // 멈춘 화살표의 가운데
let arrowY: CGFloat = 8
let arrowMargin: CGFloat = 1.2   // 화살표 윤곽에서 투명하게 파내는 폭
// 흐르는 화살표의 장면 — 위에서 옅게 나타나 내려오며 또렷해지고 아래에서 옅어진다 (rise: arrowY 에서 올리는 거리)
let arrowFrames: [(rise: CGFloat, opacity: CGFloat)] = [(2.5, 0.45), (0.8, 1), (-0.8, 1), (-2.5, 0.45)]

// SwiftBar 가 색 이름을 읽는 색 공간 (calibrated) 을 따른다
let orange = NSColor(calibratedRed: 1, green: 0xa5 / 255, blue: 0, alpha: 1)
let gray = NSColor(calibratedRed: 0x80 / 255, green: 0x80 / 255, blue: 0x80 / 255, alpha: 1)
let red = NSColor(srgbRed: 1, green: 0x42 / 255, blue: 0x45 / 255, alpha: 1)
let arrowOnLightBar = NSColor(srgbRed: 0.15, green: 0.22, blue: 0.35, alpha: 1)
let arrowOnDarkBar = NSColor.white

let marks = [
    Mark(name: "ON", symbol: "cup.and.saucer.fill", color: orange, rise: 1, badgeX: 11),
    Mark(name: "OFF", symbol: "moon.zzz", color: gray, rise: 1.5, badgeX: 9),
]

func makeSymbol(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor) -> NSImage {
    let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight).applying(.init(paletteColors: [color]))

    return NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(config)!
}

// 커피잔 · 달과 배지를 그린 2배 해상도의 PNG 를 base64 로
func makeIcon(_ mark: Mark, _ drawBadge: ((NSGraphicsContext) -> Void)? = nil) -> String {
    let image = makeSymbol(mark.symbol, symbolSize, .regular, mark.color)
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvasWidth * 2), pixelsHigh: Int(canvasHeight * 2), bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = NSSize(width: canvasWidth, height: canvasHeight)

    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = context
    image.draw(at: NSPoint(x: 0, y: (canvasHeight - image.size.height) / 2 + mark.rise), from: .zero, operation: .sourceOver, fraction: 1)
    drawBadge?(context)
    context.flushGraphics()

    return bitmap.representation(using: .png, properties: [:])!.base64EncodedString()
}

// 빨간 동그라미 안의 흰 글자
func makeAlertIcon(_ mark: Mark, _ text: String, fontSize: CGFloat = 8.5) -> String {
    makeIcon(mark) { context in
        let circle = NSRect(x: mark.badgeX, y: badgeY, width: badgeDiameter, height: badgeDiameter)
        context.compositingOperation = .destinationOut
        NSColor.black.setFill()
        NSBezierPath(ovalIn: circle.insetBy(dx: -badgeMargin, dy: -badgeMargin)).fill()
        context.compositingOperation = .sourceOver
        red.setFill()
        NSBezierPath(ovalIn: circle).fill()

        let label = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .heavy), .foregroundColor: NSColor.white])
        let labelSize = label.size()
        label.draw(at: NSPoint(x: circle.midX - labelSize.width / 2, y: circle.midY - labelSize.height / 2))
    }
}

// "밝은 막대용,어두운 막대용"
func makeArrowIcons(_ mark: Mark, rise: CGFloat = 0, opacity: CGFloat = 1) -> String {
    [arrowOnLightBar, arrowOnDarkBar].map { color in
        makeIcon(mark) { _ in
            let arrow = makeSymbol("arrow.down", arrowSize, .heavy, color)
            let origin = NSPoint(x: arrowX - arrow.size.width / 2, y: arrowY - arrow.size.height / 2 + rise)

            // 흐를 때도 멈춘 자리만 파낸다 — 장면마다 따라 파내면 커피잔 · 달의 모양이 바뀌어 흔들려 보인다
            for angle in stride(from: 0, to: 2 * CGFloat.pi, by: .pi / 12) {
                let edge = NSPoint(x: origin.x + arrowMargin * cos(angle), y: origin.y + arrowMargin * sin(angle) - rise)
                arrow.draw(at: edge, from: .zero, operation: .destinationOut, fraction: 1)
            }

            arrow.draw(at: origin, from: .zero, operation: .sourceOver, fraction: opacity)
        }
    }.joined(separator: ",")
}

func printList(_ name: String, _ values: [String]) {
    print("\(name)=(")
    values.forEach { print("'\($0)'") }
    print(")")
}

print("# scripts/menu-icons.swift 가 만든 파일 — 손으로 고치지 않는다")
print("# shellcheck shell=bash disable=SC2034")

for mark in marks {
    print("\(mark.name)_ICON='\(makeIcon(mark))'")
    print("\(mark.name)_PROBLEM_ICON='\(makeAlertIcon(mark, "!"))'")

    // 안 본 지적 1~9건, 마지막은 그보다 많을 때
    printList("\(mark.name)_COUNT_ICONS", (1...maxCount).map { makeAlertIcon(mark, "\($0)") } + [makeAlertIcon(mark, "\(maxCount)+", fontSize: 6.5)])

    // 멈춘 화살표는 새 버전, 차례로 바꾸는 장면들은 도는 중
    print("\(mark.name)_NEW_ICON='\(makeArrowIcons(mark))'")
    printList("\(mark.name)_ARROW_ICONS", arrowFrames.map { makeArrowIcons(mark, rise: $0.rise, opacity: $0.opacity) })
}
