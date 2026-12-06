// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Braden Bowdish
// The installer's picture: a cardboard box marked FNV-MAC (Resources/Logo.png, a transparent 1024 x 1024 PNG).
// build.sh copies it into the app's Resources and makes the app's icon from it; the sidebar shows it here.
import AppKit
import SwiftUI

struct BoxIcon: View {
  var size: CGFloat = 1024

  private static let logo: NSImage? = Bundle.main.image(forResource: "Logo")

  var body: some View {
    Group {
      if let logo = Self.logo {
        Image(nsImage: logo).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
      } else {
        // run outside the app bundle (swift run): no Logo.png beside it
        Image(systemName: "shippingbox.fill").resizable().aspectRatio(contentMode: .fit).foregroundStyle(.orange)
      }
    }
    .frame(width: size, height: size)
  }
}
