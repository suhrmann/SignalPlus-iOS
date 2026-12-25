//
// Fork addition (not part of upstream Signal-iOS).
// SPDX-License-Identifier: AGPL-3.0-only
//

import AVFoundation
import SignalServiceKit

extension CallService {

    enum CallWithoutScreenResult {
        case started
        case alreadyInCall
        case notRegistered
        case noMicrophonePermission
        case safetyNumberChanged
    }

    /// Starts an audio call without the iPhone's screen, e.g. from CarPlay or
    /// Siri in the car while Signal+ runs in the background.
    ///
    /// The normal path asks for permissions and confirms changed safety numbers
    /// in sheets on the iPhone, which nobody sees there. This path only calls
    /// when nothing needs confirming; CallKit shows the call on the car's screen.
    @MainActor
    func initiateIndividualCallWithoutScreen(thread: TSContactThread) -> CallWithoutScreenResult {
        guard callServiceState.currentCall == nil else {
            return .alreadyInCall
        }
        let tsAccountManager = DependenciesBridge.shared.tsAccountManager
        guard
            tsAccountManager.registrationStateWithMaybeSneakyTransaction.isRegistered,
            let localDeviceId = tsAccountManager.storedDeviceIdWithMaybeTransaction.ifValid
        else {
            return .notRegistered
        }
        guard AVAudioSession.sharedInstance().recordPermission == .granted else {
            Logger.warn("Signal+: not calling without the screen; no microphone permission")
            return .noMicrophonePermission
        }
        let untrustedThreshold = Date(timeIntervalSinceNow: -OWSIdentityManagerImpl.Constants.defaultUntrustedInterval)
        let untrustedIdentity = SSKEnvironment.shared.databaseStorageRef.read { tx in
            DependenciesBridge.shared.identityManager.untrustedIdentityForSending(
                to: thread.contactAddress,
                untrustedThreshold: untrustedThreshold,
                tx: tx,
            )
        }
        guard untrustedIdentity == nil else {
            Logger.warn("Signal+: not calling without the screen; safety number needs confirming")
            return .safetyNumberChanged
        }
        Logger.info("Signal+: starting a call without the screen")
        callUIAdapter.startAndShowOutgoingCall(
            thread: thread,
            prepareResult: CallStarter.PrepareToStartCallResult(localDeviceId: localDeviceId),
            hasLocalVideo: false,
        )
        return .started
    }
}
