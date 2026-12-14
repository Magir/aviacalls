import Foundation

/// Узел дерева Accessibility, снятый с окна Zoom.
public struct AXNode: Codable, Equatable, Sendable {
    public var role: String
    public var roleDescription: String?
    public var identifier: String?
    public var title: String?
    public var description: String?
    public var value: String?
    public var children: [AXNode]
    /// Положение и размер в точках экрана. Читаем только у окна и плиток участников: по ним ищем, вокруг кого рамка.
    public var frame: CGRect?

    public init(role: String, roleDescription: String? = nil, identifier: String? = nil, title: String? = nil,
                description: String? = nil, value: String? = nil, children: [AXNode] = [], frame: CGRect? = nil) {
        self.role = role; self.roleDescription = roleDescription; self.identifier = identifier
        self.title = title; self.description = description; self.value = value; self.children = children; self.frame = frame
    }
}

/// Всё, что читаем из Zoom за один опрос. В таком виде лежат фикстуры тестов.
public struct ZoomRawSnapshot: Codable, Equatable, Sendable {
    public var window: AXNode
    public var muteMenuTitle: String?
    public init(window: AXNode, muteMenuTitle: String?) { self.window = window; self.muteMenuTitle = muteMenuTitle }
}

public struct Participant: Codable, Equatable, Sendable {
    public var name: String
    public var micOn: Bool?   // nil — состояние не прочиталось
    public var isMe: Bool
    public init(name: String, micOn: Bool?, isMe: Bool) { self.name = name; self.micOn = micOn; self.isMe = isMe }
}

public struct ZoomSnapshot: Equatable, Sendable {
    public var title: String?
    public var participants: [Participant]
    public var listOpen: Bool    // панель участников открыта — список полный
    public var myMicOn: Bool?
    public var activeSpeaker: String?   // кого Zoom сейчас считает говорящим; nil — метки нет
    public var leaveButton: Bool        // кнопка «Выйти» есть только в идущей встрече
    public var sharing: Bool            // кто-то из участников показывает экран
    public var speakerView: Bool        // вид «Докладчик»: метки говорящего в AX тогда нет, есть только рамка на кадре
    public var tiles: [SpeakerTile]     // плитки, у которых AX отдал координаты
    public var windowFrame: CGRect?     // окно, из которого снят снимок, в точках экрана
    public init(title: String?, participants: [Participant], listOpen: Bool, myMicOn: Bool?, activeSpeaker: String? = nil,
                leaveButton: Bool = false, sharing: Bool = false, speakerView: Bool = false, tiles: [SpeakerTile] = [],
                windowFrame: CGRect? = nil) {
        self.title = title; self.participants = participants; self.listOpen = listOpen; self.myMicOn = myMicOn
        self.activeSpeaker = activeSpeaker; self.leaveButton = leaveButton; self.sharing = sharing
        self.speakerView = speakerView; self.tiles = tiles; self.windowFrame = windowFrame
    }

    /// Окно с идентификатором встречи бывает пустым ещё до входа в неё: название окна и меню микрофона
    /// встречу не подтверждают, участники или кнопка выхода — подтверждают.
    public var inMeeting: Bool { leaveButton || !participants.isEmpty }
}

public struct Word: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String
    public var p: Float?   // уверенность Whisper в слове, 0…1; nil в segments.json, записанных до того, как мы её сохраняли
    public init(start: Double, end: Double, text: String, p: Float? = nil) { self.start = start; self.end = end; self.text = text; self.p = p }
}

public struct Utterance: Codable, Equatable, Sendable {
    public var start: Double
    public var speaker: String
    public var text: String
    public init(start: Double, speaker: String, text: String) { self.start = start; self.speaker = speaker; self.text = text }
}
