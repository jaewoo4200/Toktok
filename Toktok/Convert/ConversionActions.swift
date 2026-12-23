import Foundation
import ToktokCore

/// 변환·도구·액션 엔진의 액션 등록 (SPEC F-31, F-32, F-33, F-40). 드래그 휠과 검색창의 → 액션 목록이 같은 레지스트리를 쓴다.
/// 등록 순서가 휠과 목록의 표시 순서다. 변환은 메뉴 하나(ConvertMenuAction)가 입력에 맞게 펼쳐지고, 도구는 묶음(FileActionGroup)으로 2단이 된다.
@MainActor
enum ConversionActions {
    /// 등록할 액션들 (설정·변환기 모음을 주면 그것을 쓰는 인스턴스로 — 테스트용)
    static func makeAll(settings: DragWheelSettings? = nil, converters: ConverterRegistry? = nil) -> [ItemAction] {
        let converters = converters ?? settings.map { ConverterRegistry(settings: $0) } ?? .shared
        var actions: [ItemAction] = []
        // 변환 (F-31)
        actions.append(ConvertMenuAction(converters: converters, settings: settings))
        // 도구 (F-32): 이미지, PDF, 영상, 오디오, 문서·자막, 압축
        actions += ImageTools.makeAll(settings: settings)
        actions += PDFTools.makeAll(settings: settings)
        actions += VideoTools.makeAll(settings: settings)
        actions += AudioTools.makeAll(settings: settings)
        actions += DocumentTools.makeAll(settings: settings, converters: converters)
        actions += ArchiveTools.makeAll(settings: settings, converters: converters)
        // 액션 (F-33). 열기·Finder 에서 보기·경로 복사·터미널·휴지통은 FileActions.swift 에 이미 있다.
        actions.append(AirDropAction())
        actions.append(CopyToFolderAction(settings: settings))
        actions.append(MoveToFolderAction(settings: settings))
        actions.append(FloatFileAction())
        return actions
    }

    static func register(in registry: ActionRegistry) {
        for action in makeAll() {
            registry.register(action)
        }
    }
}
