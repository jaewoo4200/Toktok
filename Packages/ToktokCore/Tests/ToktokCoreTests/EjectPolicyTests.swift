import Foundation
import Testing
@testable import ToktokCore

@Suite("EjectPolicy")
struct EjectPolicyTests {
    private let volumes = [
        MountedVolume(path: "/", name: "Macintosh HD", isRootFileSystem: true),
        MountedVolume(path: "/Volumes/USB", name: "USB", isEjectable: true, isRemovable: true, isInternal: false),
        MountedVolume(path: "/Volumes/Backup", name: "Backup", isEjectable: true, isInternal: false),
        MountedVolume(path: "/Volumes/backup2", name: "backup2", isEjectable: true, isInternal: false),
        MountedVolume(path: "/Volumes/Installer", name: "Installer", isEjectable: true),
        MountedVolume(path: "/Volumes/Share", name: "Share", isLocal: false),
        MountedVolume(path: "/Volumes/Data", name: "Data"),
        MountedVolume(path: "/System/Volumes/Data", name: "Data", isInternal: true),
    ]

    private func names(_ scope: EjectScope, _ exclusions: [String] = []) -> [String] {
        EjectPolicy.filter(volumes, scope: scope, exclusions: exclusions).map(\.name)
    }

    @Test func scopes() {
        #expect(names(.ejectable) == ["USB", "Backup", "backup2", "Installer", "Share"])
        #expect(names(.removableOnly) == ["USB"])
        #expect(names(.allVolumes) == ["USB", "Backup", "backup2", "Installer", "Share", "Data"])
    }

    @Test func exclusionsUseWildcardsAndCharacterClasses() {
        #expect(names(.ejectable, ["[Bb]ackup*"]) == ["USB", "Installer", "Share"])
        #expect(names(.ejectable, ["Backup"]) == ["USB", "backup2", "Installer", "Share"])
        #expect(names(.ejectable, ["*"]) == [])
        #expect(names(.ejectable, ["Inst?ller", "  ", ""]) == ["USB", "Backup", "backup2", "Share"])
        #expect(names(.ejectable, ["[!U]*"]) == ["USB"])
        // 이름 대신 /Volumes 아래 폴더 이름으로도 맞춘다
        let renamed = [MountedVolume(path: "/Volumes/SD_CARD", name: "사진", isRemovable: true)]
        #expect(EjectPolicy.filter(renamed, scope: .removableOnly, exclusions: ["SD_*"]).isEmpty)
    }

    @Test func globMatchesKoreanCharactersAndNFDNames() {
        #expect(GlobPattern.matches("백?", "백업"))
        #expect(GlobPattern.matches("[백팩]업*", "팩업 2026"))
        #expect(!GlobPattern.matches("[!백]업", "백업"))
        #expect(GlobPattern.matches("[가-힣]*", "사진"))
        #expect(!GlobPattern.matches("[가-힣]*", "Photos"))
        // NFD 로 온 이름(HFS+·exFAT)도 NFC 로 친 패턴과 맞는다
        let nfd = "백업".decomposedStringWithCanonicalMapping
        #expect(nfd.unicodeScalars.count != "백업".unicodeScalars.count)
        #expect(GlobPattern.matches("백업*", nfd))
        #expect(GlobPattern.matches("??", nfd))
    }

    @Test func globHandlesEscapesAndUnclosedBrackets() {
        #expect(GlobPattern.matches(#"a\*b"#, "a*b"))
        #expect(!GlobPattern.matches(#"a\*b"#, "axb"))
        #expect(GlobPattern.matches("[abc", "[abc"))
        #expect(GlobPattern.matches("[]]x", "]x"))
        #expect(GlobPattern.matches("**a", "a"))
        #expect(!GlobPattern.matches("?", ""))
        let korean = [MountedVolume(path: "/Volumes/Backup", name: "백업 디스크", isEjectable: true)]
        #expect(EjectPolicy.filter(korean, scope: .ejectable, exclusions: ["백업*"]).isEmpty)
    }

}
