// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Braden Bowdish
// The installer's picture: an orange box seen from above, F on its left side, N | V on top and an apple on the
// front. The same drawing is the sidebar's picture and, rendered by build.sh (--render-icon), the app's icon.
import AppKit
import SwiftUI

struct BoxIcon: View {
  var size: CGFloat = 1024

  // drawn on a 1024 x 1024 canvas: the box's edge is L, the corner nearest the viewer at the middle
  private static let L: CGFloat = 400
  private static let c30: CGFloat = 0.8660254

  private static let topColor = Color(red: 0.96, green: 0.66, blue: 0.27)
  private static let leftColor = Color(red: 0.87, green: 0.52, blue: 0.17)
  private static let frontColor = Color(red: 0.74, green: 0.41, blue: 0.11)
  private static let ink = Color(red: 0.23, green: 0.13, blue: 0.05)

  var body: some View {
    let L = Self.L, k = Self.c30
    ZStack(alignment: .topLeading) {
      // a soft shadow on the ground under the box
      Ellipse()
        .fill(.black.opacity(0.22))
        .frame(width: 2 * k * L * 0.96, height: L * 0.5)
        .blur(radius: 22)
        .offset(x: 512 - k * L * 0.96, y: 912 - L * 0.42)

      // each face is an L x L square, then sheared onto the box: (x unit, y unit, where its corner goes)
      face(Self.topColor) { nv }
        .transformEffect(CGAffineTransform(a: k, b: -0.5, c: k, d: 0.5, tx: 512 - k * L, ty: 512 - L / 2))
      face(Self.leftColor) { letterF }
        .transformEffect(CGAffineTransform(a: k, b: 0.5, c: 0, d: 1, tx: 512 - k * L, ty: 512 - L / 2))
      face(Self.frontColor) { apple }
        .transformEffect(CGAffineTransform(a: k, b: -0.5, c: 0, d: 1, tx: 512, ty: 512))
    }
    .frame(width: 1024, height: 1024, alignment: .topLeading)
    .scaleEffect(size / 1024, anchor: .topLeading)
    .frame(width: size, height: size, alignment: .topLeading)
  }

  /// A side of the box: its color, a lighter rim and darker edge, and what is painted on it.
  private func face<Content: View>(_ color: Color, @ViewBuilder content: () -> Content) -> some View {
    let L = Self.L
    return ZStack {
      Rectangle().fill(color)
      Rectangle()
        .strokeBorder(.white.opacity(0.18), lineWidth: 10)
        .padding(8)
      Rectangle().strokeBorder(Self.ink.opacity(0.35), lineWidth: 6)
      content().foregroundStyle(Self.ink.opacity(0.88))
    }
    .frame(width: L, height: L)
  }

  private var letterF: some View {
    Text("F")
      .font(.system(size: Self.L * 0.72, weight: .black))
  }

  private var nv: some View {
    HStack(spacing: Self.L * 0.07) {
      Text("N")
      Rectangle().frame(width: Self.L * 0.045, height: Self.L * 0.5)
      Text("V")
    }
    .font(.system(size: Self.L * 0.46, weight: .black))
  }

  /// An apple, drawn here: a round fruit with a stem and a leaf.
  private var apple: some View {
    let s = Self.L * 0.62 / 100
    return ZStack(alignment: .topLeading) {
      Path { p in
        p.move(to: CGPoint(x: 50, y: 30))
        p.addCurve(to: CGPoint(x: 92, y: 54), control1: CGPoint(x: 62, y: 18), control2: CGPoint(x: 94, y: 28))
        p.addCurve(to: CGPoint(x: 66, y: 97), control1: CGPoint(x: 90, y: 80), control2: CGPoint(x: 78, y: 97))
        p.addCurve(to: CGPoint(x: 50, y: 93), control1: CGPoint(x: 58, y: 97), control2: CGPoint(x: 55, y: 93))
        p.addCurve(to: CGPoint(x: 34, y: 97), control1: CGPoint(x: 45, y: 93), control2: CGPoint(x: 42, y: 97))
        p.addCurve(to: CGPoint(x: 8, y: 54), control1: CGPoint(x: 22, y: 97), control2: CGPoint(x: 10, y: 80))
        p.addCurve(to: CGPoint(x: 50, y: 30), control1: CGPoint(x: 6, y: 28), control2: CGPoint(x: 38, y: 18))
        p.closeSubpath()
      }
      Path { p in
        p.move(to: CGPoint(x: 49, y: 32))
        p.addQuadCurve(to: CGPoint(x: 55, y: 8), control: CGPoint(x: 49, y: 16))
      }
      .stroke(style: StrokeStyle(lineWidth: 6, lineCap: .round))
      Ellipse()
        .frame(width: 26, height: 11)
        .rotationEffect(.degrees(-28))
        .offset(x: 56, y: 6)
    }
    .frame(width: 100, height: 100, alignment: .topLeading)
    .scaleEffect(s)
    .frame(width: 100 * s, height: 100 * s)
    .offset(y: Self.L * 0.02)
  }

  /// Writes the icon as a 1024 x 1024 PNG (build.sh turns it into the app's .icns).
  @MainActor
  static func render(to path: String) -> Bool {
    let renderer = ImageRenderer(content: BoxIcon(size: 1024))
    renderer.scale = 1
    guard let cg = renderer.cgImage,
      let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    else { return false }
    return (try? png.write(to: URL(fileURLWithPath: path))) != nil
  }
}
