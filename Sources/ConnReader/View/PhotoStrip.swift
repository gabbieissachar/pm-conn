// The photos' two views (slice D2): the button left of the box, which opens the system's file picker for images, and the strip of thumbnails above the
// box, each with its own remove button. A tile is drawn from the bytes the person picked (never fetched from anywhere); a format the system cannot
// draw shows its kind. A photo the reader refused is outlined and says why when hovered. While a message is held or on its way nothing can be removed.
// Compiles for macOS and iOS.
import SwiftUI
import UniformTypeIdentifiers

struct PhotoButton: View {
    @ObservedObject var photos: PhotosExtension
    @ObservedObject var bar: MessageBarModel

    var body: some View {
        let _ = bar.tick
        Button { photos.importing = true } label: {
            // The button style's padding makes up the rest of the icon button's size.
            Image(systemName: "photo").frame(width: BarStyle.iconWidth - 2 * BarStyle.addPad, height: BarStyle.iconHeight - 2 * BarStyle.buttonPadY)
        }
            .buttonStyle(BarButtonStyle(filled: false))
            .disabled(!photos.canAdd)
            .help(photos.offReason ?? "Add photos (you can also paste or drop pictures)")
            .accessibilityLabel("Add photos")
            .accessibilityIdentifier("native-reader-bar-photo")
            .fileImporter(isPresented: $photos.importing, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { photos.add(urls: urls) }
            }
    }
}

struct PhotoStrip: View {
    @ObservedObject var photos: PhotosExtension
    @ObservedObject var bar: MessageBarModel
    static let side: CGFloat = 56

    var body: some View {
        let _ = photos.version
        let locked = bar.isHeld || bar.flight || bar.sendingHere
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(photos.photos, id: \.key) { photo in tile(photo, locked: locked) }
            }
            .padding(.vertical, 4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Photos to send")
        .accessibilityIdentifier("native-reader-bar-photos")
    }

    private func tile(_ photo: Photo, locked: Bool) -> some View {
        ZStack(alignment: .topTrailing) {
            picture(photo)
                .frame(width: Self.side, height: Self.side)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(photo.error.isEmpty ? BarStyle.color(BarStyle.line) : BarStyle.color(BarStyle.bad), lineWidth: photo.error.isEmpty ? 1 : 2))
            Button { photos.remove(key: photo.key) } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 22)).symbolRenderingMode(.palette).foregroundStyle(.white, Color.black.opacity(0.66))
            }
            .buttonStyle(.plain).disabled(locked).opacity(locked ? 0.4 : 1)
            .padding(4)
            .help("Remove this photo")
            .accessibilityLabel("Remove \(photo.name)")
        }
        .help(photo.error.isEmpty ? "\(photo.name) \u{00B7} \(PhotoRules.size(photo.size))" : photo.error)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(photo.name)
        .accessibilityIdentifier("native-reader-bar-photo-\(photo.key)")
    }

    @ViewBuilder private func picture(_ photo: Photo) -> some View {
        if let img = photos.thumbnail(for: photo) {
            Image(decorative: img, scale: 1).resizable().scaledToFill()
        } else {
            ZStack {
                BarStyle.color(BarStyle.code)
                Text(PhotoRules.kind(of: photo.name)).font(.system(size: 12, weight: .semibold)).foregroundStyle(BarStyle.color(BarStyle.muted))
            }
        }
    }
}
