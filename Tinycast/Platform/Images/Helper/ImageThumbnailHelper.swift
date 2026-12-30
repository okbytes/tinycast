import Foundation

@main
nonisolated enum ImageThumbnailHelper {
    static func main() {
        exit(ImageThumbnailWriter.run(CommandLine.arguments) ? 0 : 1)
    }
}
