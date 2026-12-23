import Foundation

/// 검색 결과 항목의 종류. 랭킹 보조(kindPriority)와 아이콘·액션 선택에 쓰인다.
public enum ItemKind: String, Codable, Sendable, CaseIterable, Hashable {
    case application
    case preferencePane
    case folder
    case file
    case image
    case textFile
    case document
    case contact
    case command
    case webSearch
    case calculation
    /// 클립보드 기록 항목 (F-13)
    case clipboard
    case other
}

/// 아이콘을 어떻게 그릴지에 대한 힌트. Core 는 AppKit 을 모르므로 값으로만 전달한다.
public enum IconHint: Codable, Sendable, Hashable {
    case fileAtPath(String)
    case systemSymbol(String)
    /// 이미지 데이터 그대로 (연락처 사진 등 파일이 아닌 작은 이미지)
    case imageData(Data)
    case none
}

/// 모든 프로바이더가 반환하는 공통 결과 모델 (값 타입, Sendable).
public struct SearchItem: Identifiable, Sendable, Hashable, Codable {
    /// 안정적인 고유 ID. 예: "app:/Applications/Safari.app", "file:/Users/me/a.txt". 사용 학습의 키.
    public var id: String
    public var title: String
    public var subtitle: String?
    public var kind: ItemKind
    /// 파일 시스템 경로 (있을 때만)
    public var path: String?
    /// 매칭에 쓰는 문자열들: 제목, 별칭(영문/한글 이름, 번들 이름), 초성 문자열 등. 프로바이더가 미리 계산한다.
    public var matchKeys: [String]
    public var icon: IconHint
    /// 프로바이더 고유 데이터 (예: 연락처 전화번호, 웹 검색 URL)
    public var payload: [String: String]
    /// 종류별 기본 우선순위 (0...100). 앱 100, 환경설정 패널 90, 폴더 60, 파일 40 권장.
    public var kindPriority: Int
    /// 파일·폴더의 최근 사용·수정 시각: macOS 메타데이터의 최근 사용 시각(kMDItemLastUsedDate)과 내용 수정 시각
    /// (kMDItemContentModificationDate) 중 늦은 것. 학습 기록이 없는 파일을 같은 매칭 종류 안에서 최근 것부터 보여주는 데 쓴다
    /// (`RankCandidate.recency`). 파일·폴더 결과만 채운다 (앱·연락처·키워드 항목은 nil).
    public var recency: Date?

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        kind: ItemKind,
        path: String? = nil,
        matchKeys: [String]? = nil,
        icon: IconHint = .none,
        payload: [String: String] = [:],
        kindPriority: Int = 50,
        recency: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
        self.path = path
        self.matchKeys = matchKeys ?? [title]
        self.icon = icon
        self.payload = payload
        self.kindPriority = kindPriority
        self.recency = recency
    }

    public var url: URL? { path.map { URL(fileURLWithPath: $0) } }
}
