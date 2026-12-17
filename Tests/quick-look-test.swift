import Foundation

@main
struct QuickLookTests {
    static func main() {
        func file(_ name: String) -> URL { URL(filePath: "/tmp/\(name)", directoryHint: .notDirectory) }
        for name in [
            "a.png", "a.svg", "a.pdf", "a.txt", "a.SWIFT", "a.json", "a.xml", "a.plist", "a.csv", "a.html",
            "a.rtf", "a.docx", "a.xlsx", "a.pptx", "a.ttf", "a.ics", "a.eml", "a.usdz", "a.stl", "a.mp4",
            "a.mov", "a.mp3", "a.flac"
        ] {
            precondition(QuickLookPolicy.supports(file(name)), name)
        }
        for name in [
            "a.ts", "a.mts", "a.yml", "a.css", "a.zip", "a.rss", "a.xib", "a.mobileconfig", "a.vcf", "a.mid",
            "a.unknownextension", "Makefile", ".gitignore"
        ] {
            precondition(!QuickLookPolicy.supports(file(name)), name)
        }
        precondition(!QuickLookPolicy.supports(file("a.pdf"), isDirectory: true))
    }
}
