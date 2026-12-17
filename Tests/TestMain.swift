import Foundation

@main
struct JotTests {
    static func main() {
        AccentPaletteTests.run()
        AppDataMigrationTests.run()
        AutomaticMicrophoneTests.run()
        CancelledDictationTests.run()
        DictationFlowTests.run()
        FlowPillCoreTests.run()
        HistoryRetentionTests.run()
        HoldTapHintTests.run()
        JotBridgeTests.run()
        PipelineHistoryItemTests.run()
        RecordingCaptureTimingTests.run()
        ReplacementRulesTests.run()
        RuleCleanupTests.run()
        SpokenEmojiTests.run()
        ShortcutCoreTests.run()
        StyleRulesTests.run()
        WhisperAudioTests.run()
        WhisperSettingsTests.run()
        SpeakingSpeedTests.run()
        JotInsightsTests.run()
        DeliveryQueueTests.run()
        ClipboardPlanTests.run()
        UpdaterTests.run()
        PolishTests.run()
        PersonalStyleTests.run()
        ScreenContextTests.run()
        PasteTextTests.run()
        IslandTests.run()
        print("JotTests passed")
    }
}
