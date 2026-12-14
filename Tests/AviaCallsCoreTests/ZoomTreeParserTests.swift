import Foundation
import Testing
@testable import AviaCallsCore

func tile(_ d: String) -> AXNode { AXNode(role: "AXTabGroup", description: d) }
func row(_ text: String, buttons: [String] = [], id: String = "ZMHCTableItemType_PANELIST") -> AXNode {
    AXNode(role: "AXRow", children: [AXNode(role: "AXCell", identifier: id,
        children: [AXNode(role: "AXStaticText", value: text)] + buttons.map { AXNode(role: "AXButton", description: $0) })])
}
func window(_ kids: [AXNode]) -> AXNode { AXNode(role: "AXWindow", identifier: "zm.meeting.window.main", children: kids) }
func parse(_ kids: [AXNode], menu: String? = nil) -> ZoomSnapshot { ZoomTreeParser.parse(window: window(kids), muteMenuTitle: menu) }
func loadRaw(_ name: String) throws -> ZoomRawSnapshot {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try JSONDecoder().decode(ZoomRawSnapshot.self, from: Data(contentsOf: url))
}

@Suite struct ZoomTreeParserTests {
    @Test func mergesTilesAndList() {
        let s = parse([
            tile("Ivan Testov, Звук компьютера включен, Video off"),
            tile("тест тестов, Звук компьютера выключен, Video on"),
            AXNode(role: "AXScrollArea", children: [AXNode(role: "AXOutline", children: [
                row("Ivan Testov (Организатор, я)", buttons: ["Остановить видео", "Выключить звук"]),
                row("тест тестов (Гость)", buttons: ["Попросить включить видео", "Попросить вкл"]),
            ])]),
        ])
        #expect(s.participants == [
            Participant(name: "Ivan Testov", micOn: true, isMe: true),
            Participant(name: "тест тестов", micOn: false, isMe: false),
        ])
        #expect(s.listOpen)
    }

    @Test func tilesOnlyWhenPanelClosed() {
        let s = parse([tile("Ivan Testov, Звук компьютера включен, Video off")])
        #expect(s.participants == [Participant(name: "Ivan Testov", micOn: true, isMe: false)])
        #expect(!s.listOpen)
    }

    @Test func listOnlyTakesMicFromRowButtons() {
        let s = parse([
            row("Ivan Testov (Организатор, я)", buttons: ["Начать видео", "Включить звук"]),
            row("тест тестов (Гость)", buttons: ["Попросить включить видео", "Выключить звук"]),
        ])
        #expect(s.participants == [
            Participant(name: "Ivan Testov", micOn: false, isMe: true),
            Participant(name: "тест тестов", micOn: true, isMe: false),
        ])
    }

    @Test func englishStrings() {
        let s = parse([
            tile("John Doe, Computer audio unmuted, Video off"),
            tile("Jane Roe, Computer audio muted, Video on"),
            row("John Doe (Host, me)", buttons: ["Mute"]),
        ])
        #expect(s.participants == [
            Participant(name: "John Doe", micOn: true, isMe: true),
            Participant(name: "Jane Roe", micOn: false, isMe: false),
        ])
    }

    @Test func nameWithComma() {
        let s = parse([tile("Doe, John, Звук компьютера выключен, Video off")])
        #expect(s.participants.map(\.name) == ["Doe, John"])
    }

    @Test func nameWithParentheses() {
        let both = parse([tile("Anna (Aviasales), Звук компьютера включен, Video off"), row("Anna (Aviasales) (Гость)")])
        #expect(both.participants == [Participant(name: "Anna (Aviasales)", micOn: true, isMe: false)])
        let listOnly = parse([row("Anna (Aviasales)"), row("Bob (Aviasales) (Гость)")])
        #expect(listOnly.participants.map(\.name) == ["Anna (Aviasales)", "Bob (Aviasales)"])
    }

    @Test func extraTileFieldsAfterVideo() {
        let s = parse([tile("Ivan Testov, Звук компьютера включен, Video off, закреплено")])
        #expect(s.participants == [Participant(name: "Ivan Testov", micOn: true, isMe: false)])
    }

    @Test func namesakesCountAsOne() {
        let s = parse([tile("Ivan Testov, Звук компьютера выключен, Video off"), tile("Ivan Testov, Звук компьютера включен, Video off")])
        #expect(s.participants == [Participant(name: "Ivan Testov", micOn: true, isMe: false)])
    }

    @Test func titleAndMyMic() {
        let s = parse([AXNode(role: "AXButton", identifier: "MeetingTopBarInfoButton", description: "Zoom Meeting Ivan Testov")], menu: "Выключить звук")
        #expect(s.title == "Zoom Meeting Ivan Testov")
        #expect(s.myMicOn == true)
        #expect(parse([], menu: "Включить звук").myMicOn == false)
        #expect(parse([], menu: "Unmute Audio").myMicOn == false)
        #expect(parse([], menu: "Mute Audio").myMicOn == true)
    }

    @Test func hiddenToolbarGivesNoTitleButKeepsParticipants() {
        let s = parse([tile("Ivan Testov, Звук компьютера включен, Video off")])
        #expect(s.title == nil)
        #expect(s.myMicOn == nil)
        #expect(s.participants.count == 1)
    }

    @Test func readsActiveSpeakerFromTile() {
        // так Zoom 7.0.6 помечает говорящего на встрече от трёх человек (в русском интерфейсе метка тоже английская)
        let s = parse([
            tile("Ann, Звук компьютера включен, Video on"),
            tile("Bob, Звук компьютера включен, Video on, active speaker"),
        ])
        #expect(s.activeSpeaker == "Bob")
        #expect(s.participants.map(\.name) == ["Ann", "Bob"])
        #expect(parse([tile("Ann, Звук компьютера включен, Video on")]).activeSpeaker == nil)
    }

    @Test func foreignTabGroupIsIgnored() {
        let s = parse([AXNode(role: "AXTabGroup", description: "Настройки", children: [tile("Ivan Testov, Звук компьютера включен, Video off")])])
        #expect(s.participants.map(\.name) == ["Ivan Testov"])
    }

    @Test func groupHeadersAndInviteesAreNotParticipants() {
        // Zoom 7.1.9: заголовок группы «Подключение выполнено (60)» и не вошедшие приглашённые лежат в той же таблице,
        // что и люди, только тип ячейки другой
        let s = parse([
            row("Подключение выполнено (60)", id: "ZMHCTableItemType_PANELIST_Group"),
            row("Ivan Testov (Организатор, я)"),
            row("Jane Roe", id: "ZMHCTableItemType_Invitee"),
            row("Tester (Гость)", id: "ZMHCTableItemType_ATTENDEE"),
        ])
        #expect(s.participants.map(\.name) == ["Ivan Testov", "Tester"])
        #expect(s.listOpen)
    }

    @Test func botsAreNotParticipants() {
        let s = parse([
            tile("Fireflies.ai Notetaker Ivan, Звук компьютера выключен, Video off"),
            tile("read.ai meeting notes, Звук компьютера включен, Video off, active speaker"),
            tile("Ann, Звук компьютера включен, Video on"),
            row("Fireflies.ai Notetaker Ivan (Гость)"),
        ])
        #expect(s.participants.map(\.name) == ["Ann"])
        #expect(s.activeSpeaker == nil)
    }

    @Test func detectsSomeoneElsesScreenShare() {
        // при чужой демонстрации в окне появляется вкладка «Экран (Имя)» с нелокализованной кнопкой «Change screen»
        let s = parse([tile("Ann, Звук компьютера включен, Video on"), AXNode(role: "menu button", description: "Change screen")])
        #expect(s.sharing)
        #expect(!parse([tile("Ann, Звук компьютера включен, Video on")]).sharing)
    }

    @Test func speakerViewAndTileFrames() {
        let ann = AXNode(role: "AXTabGroup", description: "Ann Lee, Звук компьютера включен, Video on",
                         frame: CGRect(x: 300, y: 130, width: 170, height: 96))
        let bob = tile("Bob Ray, Звук компьютера выключен, Video on")   // координат AX не отдал
        let s = ZoomTreeParser.parse(window: AXNode(role: "AXWindow", identifier: "zm.meeting.window.main",
                                                    children: [ann, bob, AXNode(role: "AXButton", description: "Настройки просмотра, Докладчик")],
                                                    frame: CGRect(x: 100, y: 50, width: 1440, height: 900)), muteMenuTitle: nil)
        #expect(s.speakerView)
        #expect(s.tiles == [SpeakerTile(name: "Ann Lee", frame: CGRect(x: 300, y: 130, width: 170, height: 96))])
        #expect(s.windowFrame == CGRect(x: 100, y: 50, width: 1440, height: 900))
        #expect(parse([AXNode(role: "AXButton", description: "View options, Speaker")]).speakerView)
        #expect(!parse([AXNode(role: "AXButton", description: "Настройки просмотра, Галерея")]).speakerView)
    }

    @Test func oldSnapshotsWithoutFramesStillLoad() throws {
        let raw = try loadRaw("host-panel-closed")
        #expect(raw.window.frame == nil)
        let s = ZoomTreeParser.parse(window: raw.window, muteMenuTitle: raw.muteMenuTitle)
        #expect(s.tiles.isEmpty)
        #expect(!s.participants.isEmpty)
    }
}
