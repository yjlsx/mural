"""Check required conversation UI, lifecycle and upgrade scenarios in xcresulttool JSON."""

import argparse
import json
import re
import sys


UI_CASES = (
    'SpokenConversationTests/testCleaningUnstarredHistoryRequiresConfirmationAndRetainsPhrasebook()',
    'SpokenConversationTests/testFailedDeviceDetectionOffersSourcePickerAndWaitsForManualSubmit()',
    'SpokenConversationTests/testPresentedReaderGetsAnEnglishOutputWarningBeforeAllowingSpeakerPlayback()',
    'SpokenConversationTests/testDiscardingParkedDraftRequiresConfirmationAndLeavesReopenedOriginalAndHistory()',
    'SpokenConversationTests/testWideningFavoriteSearchKeepsWordsAndOnlyRevealsMatchingHistoryOnRequest()',
    'SpokenConversationTests/testPreviewingLegacyHistoryPreservesBothConflictingTranslationsAcrossRelaunch()',
    'TranslationSmokeTests/testLargestTextKeepsCaptionsVisibleAndLanguageDirectionEditable()',
    'TranslationSmokeTests/testLargestTextKeepsKeyboardControlsReachableAndRetainsDraft()',
    'SpokenConversationTests/testInspectingOfflineReplyDirectionDoesNotChangeConversationOrSendDraft()',
    'SpokenConversationTests/testDeletingFilteredHistoryRequiresConfirmationAndLeavesConversationIntact()',
    'SpokenConversationTests/testUnavailableKeychainOffersLocalRecheckAndKeepsTypedDraftForSystemTranslation()',
    'SpokenConversationTests/testUnsavedModelCannotBeSwipedAwayAndOnlyExplicitSaveChangesTheProvider()',
    'SpokenConversationTests/testPendingKeyNeedsConsentAndSwitchingModesCannotSilentlyDiscardIt()',
    'SpokenConversationTests/testCheckingProviderFromFailedDraftOnlyResendsAfterManualRetry()',
    'SpokenConversationTests/testLiveCaptionFinalSpeakerReverseReplyAndReopenedHistory()',
    'SpokenConversationTests/testPresentedTurnOnlyStartsAReplyOnRequestInTheReadersLanguage()',
    'SpokenConversationTests/testPresentedReplyWithUnknownSourceNeedsAnExplicitDestination()',
    'SpokenConversationTests/testMicrophoneReadyCueUsesSpokenLanguageBeforeAnyTranscript()',
    'SpokenConversationTests/testFinishingSpokenReplyClosesMicAndSeparatesCancellationFromStop()',
    'SpokenConversationTests/testPresentedKeyboardReplyUsesReadersLanguageAndOnlyTranslatesOnSubmit()',
    'SpokenConversationTests/testFavoriteFromPlayingTurnReopensWithoutProviderOrReplacingDraft()',
    'SpokenConversationTests/testEnablingHistoryDoesNotExposeAFavoriteActionForAPrivateTurn()',
    'SpokenConversationTests/testUnreadableHistoryPreferenceIsExplainedOnTheHistoryPageUntilAChoiceIsMade()',
    'SpokenConversationTests/testHeadphonesLostOnHistoryPlaybackRequiresAnotherTapOnThatTurn()',
    'SpokenConversationTests/testLongFinalOriginalExpandsWithoutMovingFollowOrInterruptingPlayback()',
    'SpokenConversationTests/testLongHistoryRecordStaysCompactUntilExpandedOnRequest()',
    'SpokenConversationTests/testHistoryRowMenuCopiesWithConfirmationAndDeletesOnlyAfterAsking()',
    'SpokenConversationTests/testStartingANewTurnRevealsLiveCaptionsWithoutInterruptingReviewOnStopOrReplay()',
    'SpokenConversationTests/testTypingAReverseReplyKeepsPlayingOriginalAndAddsASeparatePlayableTurn()',
    'SpokenConversationTests/testUnavailableReplyMicrophoneOffersTypingInTheCardsDirectionWithoutSettings()',
    'SpokenConversationTests/testLeavingWhileListeningNeverSavesOrSpeaksThePreview()',
)

LIFECYCLE_CASES = (
    'TranslationLifecycleTests/testStoppingTheCatalogLeavesAnIndependentProbeAndDraftUntouched()',
    'TranslationLifecycleTests/testInvisibleSpeechEventsPreserveTheDraftAndLastReadableTranscript()',
    'TranslationAPIClientTests/testFormattingOnlySourceDoesNotLeaveTheDevice()',
    'TranslationAPIClientTests/testInvisibleFinalAnswerCannotCommitOrSpeakAnEarlierCaption()',
    'TranslationLifecycleTests/testInvisibleDeviceResultKeepsSourceWithoutSavingOrSpeakingUntilManualRetry()',
    'AppSwitcherPrivacyTests/testBackgroundCoverSurvivesCancelledForegroundReturnUntilActivationAndPreservesPresentedDraft()',
    'TranslationLifecycleTests/testSplittingQuotedArabicReplyRetainsItsDirectionAndBothUnsentPieces()',
    'TranslationAPIClientTests/testDifferentCompletionCannotCommitSpeakOrResendAPartialTranslation()',
    'TranslationLifecycleTests/testClearingKeyboardReplyOnlyRemovesTheConfirmedDraftAndLeavesPlaybackAlone()',
    'TranslationLifecycleTests/testDelayedPasteCannotReplaceAnEditOrEnterAReopenedOrDifferentEmptyDraft()',
    'TranslationLifecycleTests/testSameEndpointReauthorizationRechecksKeyAndNeverSendsDraftUntilSubmit()',
    'TranslationAPIClientTests/testSuccessfulWebPageResponsesCloseWithoutPublishingMarkupOrRetrying()',
    'TranslationAPIClientTests/testUnlabeledUTF8BOMDoesNotLoseTheFirstJSONOrStreamTranslation()',
    'TranslationHistoryTests/testFavoritePhrasebookContainsOnlyStarredPairsInHistoryOrder()',
    'TranslationLifecycleTests/testChoosingLanguageAfterFailedDetectionKeepsDraftUntilManualTranslation()',
    'TranslationAPIClientTests/testRefusedTranslationKeepsSourceForReviewAndNeverCommitsOrRepeatsAPartial()',
    'TranslationHistoryTests/testTurnHistoryStatusDistinguishesPrivateDeletedFailedAndUnconfirmedRecordsWithoutWriting()',
    'TranslationHistoryTests/testErasingAllHistoryRequiresTheReviewedRecordsAndReadabilityToStillMatch()',
    'TranslationLifecycleTests/testReturningFromSystemSettingsRechecksReplyPermissionsWithoutRequestingOrStartingCapture()',
    'TranslationAPIClientTests/testToolCallCannotSaveOrSpeakAnEarlierCaptionEvenWithASuccessfulStop()',
    'TranslationAPIClientTests/testProviderSessionAndAllAuthenticatedRequestTypesAvoidCachesAndCookies()',
    'TranslationLifecycleTests/testSplittingAtTwiceTheLimitLeavesBothDraftsReadyWithoutSendingEither()',
    'TranslationLifecycleTests/testStaleTextControlsCannotResendOrCancelAnotherProviderRequest()',
    'TranslationLifecycleTests/testStaleDeviceCancellationLeavesTheNextLocalTranslationAlone()',
    'TurnPlaybackTests/testSharedOutputConfirmationIsBoundToTheTurnAndExactDestination()',
    'TurnPlaybackTests/testInterruptionRevokesConfirmationAndSharedPortTypesCannotHideBehindAnExistingUID()',
    'TranslationLifecycleTests/testReusingIdenticalHistoryPreservesReaderDraftAndDiscardTargetsOnlyTheParkedID()',
    'TranslationHistoryTests/testHistorySearchMatchesEveryTermWithinOneBilingualRecordWithoutChangingHistory()',
    'TranslationHistoryTests/testHistoryDaySectionsFollowTheLocalCalendarWithoutReorderingRecords()',
    'ConversationDisplayTests/testPresentedArabicTranslationExposesOneMultilineLabelInItsOwnLanguage()',
    'OfflineLanguagePackTests/testOfflineSpeechReadinessSeparatesPermissionFromRecognitionSupport()',
    'OfflineLanguagePackTests/testStoppingAStalledPreparationIgnoresLateInstallationUntilExplicitRecheck()',
    'OfflineLanguagePackTests/testPreparationFailuresExplainRecoveryWithoutOverridingAnInstalledPack()',
    'OfflineLanguagePackTests/testBlockedSpeechNeverAsksForTheOtherPermissionOrOffersAnUnusableSettingsLink()',
    'OfflineLanguagePackTests/testOfflineSpeechInspectionDoesNotChangeSystemPermissions()',
    'OfflineLanguagePackTests/testPreparedReplyDirectionMatchesTheActualCardReplyInsteadOfSwappingLocaleVariants()',
    'TranslationAPIClientTests/testRetryAfterKeepsTheDraftAndBlocksEarlySendsUntilAnExplicitRetry()',
    'TranslationAPIClientTests/testSecureConnectionFailuresOfferProviderRecoveryWithoutEchoingNetworkDetails()',
    'TranslationAPIClientTests/testCorrectedFinalMessageIsTheOnlyTranslationSavedAndSpoken()',
    'TranslationAPIClientTests/testCatalogHonorsServiceWaitBeforeReadingAnOpenErrorBody()',
    'TranslationAPIClientTests/testProviderStatusMessagesSeparateBillingRateLimitsAndOutages()',
    'TranslationHistoryTests/testFailedHistoryEditsRetryOnlyTheChosenIDAgainstFreshRecords()',
    'TranslationHistoryTests/testFullHistoryOnlyEvictsTheOldestUnstarredRow()',
    'TranslationHistoryTests/testFullHistorySkipsFailedFavoriteAndKeepsItAvailableForRetry()',
    'TranslationHistoryTests/testFullProtectedHistoryDoesNotWriteUntilUserReleasesASlotAndRetries()',
    'TranslationHistoryTests/testFullFavoriteHistoryLeavesFileUntouchedUntilExplicitRetryCanFit()',
    'TranslationHistoryTests/testDismissedOrAlreadyAppliedHistoryEditsNeverReplay()',
    'ConversationKeychainTests/testOnlyItemNotFoundMeansMissingAndFailedReadsNeverReleaseAKey()',
    'TranslationLifecycleTests/testUnreadableKeychainPreservesKeyConsentAndDraftUntilExplicitRetry()',
    'TranslationLifecycleTests/testExplicitCopyWritesOnlyTheSelectedTextWithLocalScopeAndItemExpiration()',
    'TranslationLifecycleTests/testUnlockDuringPausedPreviewDoesNotSendFinalOrRestartPreviews()',
    'TranslationLifecycleTests/testConnectionDiagnosticsCannotReplaceOrResendAFailedTurn()',
    'TranslationLifecycleTests/testCancelledProbeCannotPublishOverNewProbeOrIntoConversation()',
    'TranslationLifecycleTests/testPercentageRetractsStreamingNumberBeforeOldRequestCanPublishAgain()',
    'TranslationLifecycleTests/testSilentReplyTimesOutWithoutSendingDraftOrChangingItsDirection()',
    'TranslationLifecycleTests/testMissingAudioNeverSignalsReadyOrConsumesTheReplyDraft()',
    'TranslationLifecycleTests/testObsoleteMicrophoneControlsCannotCancelTheTailOrActOnAnotherRecording()',
    'TranslationLifecycleTests/testTypedReplyLanguageBelongsToItsDraftAndSurvivesParkingAndSplitting()',
    'TranslationLifecycleTests/testMicrophoneTapSignalsReadyOnceForRealFramesEvenIfSilent()',
    'TranslationLifecycleTests/testOldInputCannotSignalReadyForNewCaptureAndEarlyWordIsRetained()',
    'TranslationLifecycleTests/testEventsArrivingWhileCaptureStartsAreHeldInOrderThenPassThrough()',
    'TranslationLifecycleTests/testLiveOutputLimitPreservesFinalSourceAndOnlyTranslatesEachPieceOnRequest()',
    'TranslationLifecycleTests/testMediaResetKeepsRecognizedDraftAndOldCallbacksCannotEnterNextRecording()',
    'TranslationLifecycleTests/testMediaResetDoesNotCancelTextTranslationOrAutomaticallySpeakItsResult()',
    'TurnPlaybackTests/testMediaResetStopsSelectedTurnAndRetiredPlayerCannotStopItsReplay()',
    'TranslationLifecycleTests/testModelDefaultTemperatureSavesWithoutReauthorizingAndOnlyAppliesToAManualRetry()',
    'TranslationAPIClientTests/testRejectedRequestSuggestsModelDefaultTemperatureOnlyWhileATemperatureIsSent()',
    'TranslationAPIClientTests/testModelReasoningPreambleIsNeverShownSavedOrSpoken()',
    'TranslationAPIClientTests/testReasoningWithoutAnAnswerAsksForAnotherModelAndQuotedTagsStayInTheTranslation()',
    'TranslationLifecycleTests/testStatusFeedbackReportsEachFailureCompletionAndNoticeOnceAndNeverForClearedMessages()',
    'TranslationLifecycleTests/testStatusFeedbackRaisedWhileListeningWaitsUntilTheMicrophoneCloses()',
    'TurnPlaybackTests/testStatusFeedbackStaysQuietForTranslationsReadAloudAndReportsAPlaybackFailureOnce()',
    'TurnPlaybackTests/testPlaybackInterruptedByLeavingTheAppIsReportedOnceAfterReturningAndOnlyWhileStillShown()',
    'SettingsStatusNoticeTests/testConnectionTestResultsCarryTheTextShownInSettingsAndAMatchingHaptic()',
    'SettingsStatusNoticeTests/testModelListAnnouncementMatchesWhatSettingsShowsIncludingBehindTheKeychainWarning()',
    'SettingsStatusNoticeTests/testVersionRowIncludesTheBuildNumberTestersAreAskedToRecord()',
    'SettingsStatusNoticeTests/testBundledHelpTopicsAreDistinctAndQuoteTheLimitsTheAppEnforces()',
)

UPGRADE_CASES = (
    'TranslationHistoryTests/testInvalidHistoryPreferencePausesNewWritesUntilExplicitChoice()',
    'ConversationPersistenceTests/testLegacyTextPreviewPreservesConflictingRowsAndRowsBeyondTheListLimit()',
    'TranslationHistoryTests/testConfirmedCleanupPreservesCurrentRowsWithConflictingIDs()',
    'TranslationHistoryTests/testLegacyRowsWithConflictingIDsCanBeRecoveredWithoutMigration()',
    'TranslationHistoryTests/testRecoveryExportsOnlyIntactCurrentRowsWithoutRepairingOrFallingBack()',
    'TranslationHistoryTests/testLegacyHistoryRecoveryRespectsRetentionAndNeverMigratesOrErasesTheOriginal()',
    'ConversationPersistenceTests/testPartialLegacyExportAndRetryPreserveOriginalArchives()',
    'ConversationPersistenceTests/testUnreadableArchivesCannotExportUntilReadableAndCanBeExplicitlyDeleted()',
    'LearningStoreTests/testLegacyLearningExportNeitherCreatesAnArchiveNorWritesBackAMigration()',
    'LearningStoreTests/testExplicitErasureDoesNotRequireDecodingAndPreservesUnrelatedDocuments()',
    'LearningStoreTests/testLegacyErasureHandlesBackupAloneWithoutCreatingStoreOrRecursivelyDeletingDirectories()',
)

REQUIRED_BUNDLES = (
    ('MuralUITests', 'UI test bundle', UI_CASES),
    ('MuralTests', 'Unit test bundle', LIFECYCLE_CASES + UPGRADE_CASES),
)

IOS17_BUNDLES = (
    ('MuralUITests', 'UI test bundle', (
        'TranslationSmokeTests/testTypingAndClearingWithoutStartingMicrophoneOrConfiguringProvider()',
        'SpokenConversationTests/testIOS17KeepsDraftUntilProviderConsentAndRestoresTranslatedHistory()',
    )),
    ('MuralTests', 'Unit test bundle', (
        'TranslationLifecycleTests/testReturningFromSystemSettingsRechecksReplyPermissionsWithoutRequestingOrStartingCapture()',
        'ConversationKeychainTests/testLegacyOrMismatchedKeyIsNeverUsedForTranslation()',
        'TranslationLifecycleTests/testSameEndpointReauthorizationRechecksKeyAndNeverSendsDraftUntilSubmit()',
        'TranslationAPIClientTests/testTransportRejectsUnapprovedDestinationOrSystemModeBeforeAnyRequest()',
        'TranslationAPIClientTests/testStreamingRequestAcceptsOrdinaryJSONWithoutRetrying()',
        'TranslationAPIClientTests/testSuccessfulWebPageResponsesCloseWithoutPublishingMarkupOrRetrying()',
        'TranslationAPIClientTests/testUnlabeledUTF8BOMDoesNotLoseTheFirstJSONOrStreamTranslation()',
        'TranslationAPIClientTests/testBufferedStreamPublishesOrderedMainActorCaptionsBeforeReturning()',
        'TranslationAPIClientTests/testNamedStreamErrorClosesConnectionAndPreservesTheUnspokenUncommittedTurn()',
        'TranslationAPIClientTests/testDifferentCompletionCannotCommitSpeakOrResendAPartialTranslation()',
        'TranslationAPIClientTests/testCorrectedFinalMessageIsTheOnlyTranslationSavedAndSpoken()',
    )),
)


def nodes(items):
    if not isinstance(items, list):
        raise ValueError('Expected an xcresulttool node list')
    for node in items:
        if not isinstance(node, dict):
            raise ValueError('Invalid xcresulttool node')
        yield node
        yield from nodes(node.get('children', []))


def case_results(bundle):
    results = {}
    for case in nodes(bundle.get('children', [])):
        if case.get('nodeType') != 'Test Case' or not case.get('nodeIdentifier'):
            continue
        outcomes = results.setdefault(case['nodeIdentifier'], [])
        outcomes.append(case.get('result', 'unknown'))
        for run in nodes(case.get('children', [])):
            if run.get('nodeType') in ('Repetition', 'Test Case Run', 'Arguments'):
                outcomes.append(run.get('result', 'unknown'))
    return results


def simulator_error(devices, expected_device, ios17):
    if (not expected_device or not isinstance(devices, list) or len(devices) != 1 or not isinstance(devices[0], dict)
            or not isinstance(devices[0].get('deviceId'), str) or devices[0]['deviceId'].lower() != expected_device.lower()):
        return f'Expected test results from exactly the selected simulator: {expected_device}'
    device = devices[0]
    if device.get('platform') != 'iOS Simulator' or not str(device.get('modelName', '')).startswith('iPhone'):
        return 'Expected an iOS Simulator report from an iPhone model'
    version = device.get('osVersion')
    if not isinstance(version, str) or not re.fullmatch(r'[0-9]+\.[0-9]+(?:\.[0-9]+)?', version):
        return 'Missing or invalid simulator osVersion in report'
    major, minor = map(int, version.split('.')[:2])
    if ios17 and major != 17:
        return f'Expected iOS 17.x, report contains iOS {version}'
    if not ios17 and (major, minor) < (18, 0):
        return f'Expected iOS 18.0 or newer, report contains iOS {version}'
    return None


def verify(report, *, ios17=False, expected_device=None):
    roots = report.get('testNodes') if isinstance(report, dict) else None
    if not isinstance(roots, list) or not roots:
        raise ValueError('No test plan in report')
    errors = []
    if expected_device is not None:
        error = simulator_error(report.get('devices'), expected_device, ios17)
        if error:
            errors.append(error)
    required_bundles = IOS17_BUNDLES if ios17 else REQUIRED_BUNDLES
    for plan in roots:
        if not isinstance(plan, dict) or plan.get('nodeType') != 'Test Plan':
            raise ValueError('Expected an xcresulttool Test Plan')
        if plan.get('result') != 'Passed':
            errors.append(f"Test plan did not pass: {plan.get('result', 'unknown')}")
        for name, kind, required in required_bundles:
            bundles = [node for node in nodes(plan.get('children', []))
                       if node.get('nodeType') == kind and node.get('name') == name]
            if not bundles:
                errors.append(f'Missing {name} {kind}')
            for bundle in bundles:
                cases = case_results(bundle)
                for identifier in required:
                    outcomes = cases.get(identifier, [])
                    if not outcomes:
                        errors.append(f'Missing: {identifier}')
                    elif any(result != 'Passed' for result in outcomes):
                        errors.append(f"{identifier}: {', '.join(map(str, outcomes))}")
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--ios17', action='store_true', help='require the iOS 17 compatibility cases instead of the current-runtime suite')
    parser.add_argument('--device-id', required=True, help='UDID of the iPhone simulator selected for this run')
    args = parser.parse_args()
    try:
        report = json.load(sys.stdin.buffer)
        errors = verify(report, ios17=args.ios17, expected_device=args.device_id)
    except ValueError as error:
        errors = [str(error)]
    if errors:
        print('\n'.join(errors), file=sys.stderr)
        return 1
    version = report['devices'][0]['osVersion']
    if args.ios17:
        print(f'Confirmed all required compatibility cases on iOS {version} Simulator.')
    else:
        print(f'Confirmed {len(UI_CASES)} UI, {len(LIFECYCLE_CASES)} lifecycle and {len(UPGRADE_CASES)} upgrade scenarios on iOS {version} Simulator.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
