import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:on_chain/sui/sui.dart';

import '../database/granite_lake_data_controllers.dart';
import '../constants/app_constants.dart';
import '../services/attestation_transaction_builder.dart';
import '../services/capture_encryption_service.dart';
import '../services/gl_session_service.dart';
import '../services/granite_lake_capture_workflow_service.dart';
import '../services/photo_attestation_service.dart';
import '../services/restore_service.dart';
import '../services/sponsor_attestation_service.dart';
import '../services/time_sync_service.dart';
import '../services/granite_lake_secure_state_service.dart';
import '../services/trade3_api_service.dart';
import '../services/trade3_deep_link_service.dart';
import '../services/trade3_token_store.dart';
import '../utils/network_error_classifier.dart';
import 'granite_lake_models.dart';

export 'granite_lake_models.dart';

final RegExp _uuidPattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

class GraniteLakeController extends ChangeNotifier {
  static GraniteLakeController? _current;

  static GraniteLakeController? get current => _current;

  GraniteLakeController()
    : _storage = const FlutterSecureStorage(
        aOptions: AndroidOptions(encryptedSharedPreferences: true),
      ),
      _dataControllers = GraniteLakeDataControllers.create() {
    _current = this;
    _secureStateService = GraniteLakeSecureStateService(storage: _storage);
    _captureWorkflowService = GraniteLakeCaptureWorkflowService();
    _photoAttestationService = PhotoAttestationService();
    _captureEncryptionService = CaptureEncryptionService();
    _trade3TokenStore = Trade3TokenStore(storage: _storage);
    _trade3ApiService = Trade3ApiService(tokenStore: _trade3TokenStore);
    _trade3DeepLinkService = Trade3DeepLinkService();
    _glSession.onSessionEnded = () => _endTrade3Link(GlLinkState.expired);
  }

  /// Shown wherever attestation is blocked by an ended Trade3 link.
  static const String relinkMessage = 'Scan the Trade3 QR code to continue.';
  static const String depositRightsMessage =
      'Insufficient rights, contact your company admin.';

  final GlSessionService _glSession = GlSessionService.shared;
  GlLinkState _glLinkState = GlLinkState.never;
  bool? _trade3CanDeposit;

  final FlutterSecureStorage _storage;
  final GraniteLakeDataControllers _dataControllers;
  late final GraniteLakeSecureStateService _secureStateService;
  late final GraniteLakeCaptureWorkflowService _captureWorkflowService;
  late final PhotoAttestationService _photoAttestationService;
  late final CaptureEncryptionService _captureEncryptionService;
  late final Trade3TokenStore _trade3TokenStore;
  late final Trade3ApiService _trade3ApiService;
  late final Trade3DeepLinkService _trade3DeepLinkService;

  /// Trade3 pairing/hierarchy/document-pinning API
  /// (design/mobile_integration.md, EP-01..EP-05).
  Trade3ApiService get trade3ApiService => _trade3ApiService;

  // ── Trade3 account pairing (design/mobile_integration.md) ─────────────────
  // EP-01 consumes a pairing code; the deep-link listener stores any arriving
  // code as "pending" so the router can hold it through onboarding (a link
  // can arrive mid-onboarding on a fresh install) and open /pair once
  // registration is complete.
  bool _isTrade3Paired = false;
  bool _isTrade3Pairing = false;
  String? _pendingTrade3PairingCode;
  StreamSubscription<String>? _trade3DeepLinkSubscription;
  StreamSubscription<Trade3LinkTarget>? _trade3TargetLinkSubscription;
  Trade3LinkTarget? _pendingLinkTarget;
  bool _linkTargetSynced = false;

  // ── Trade3 hierarchy (EP-03) ───────────────────────────────────────────────
  // Fetched on launch/manual sync. The last successful tree is cached in
  // app_config (JSON) purely so a target can still be picked offline -
  // captures are allowed offline, so the picker can't depend on a live fetch.
  List<Trade3MasterContract>? _trade3Hierarchy;
  bool _isSyncingTrade3Hierarchy = false;
  String? _trade3SyncError;
  DateTime? _trade3HierarchySyncedAt;

  // ── Trade3 capture target (EP-04) ──────────────────────────────────────────
  // The sticky hierarchy target new captures get pinned to - like the local
  // project selection, set from the capture flow and read at persist time.
  Trade3TargetSelection? _selectedTrade3Target;
  final Map<String, Future<void>> _trade3UploadsInFlight = {};
  bool _trade3ResyncRequested = false;

  static const String _queueEncryptionLogTag = '[QueueEncryption]';
  // Offline-queue at-rest encryption (offline-capture design doc §7.3,
  // intentionally modified): independent of the 30-minute signing session
  // above. A single "unlock to submit" prompt batch-decrypts every
  // currently-queued row's payload into this cache; it's destroyed either
  // when this 5-minute window elapses or the moment the queue drains to
  // empty, whichever comes first - never left to ride the general session's
  // own, longer, lifecycle.
  final Map<String, Map<String, dynamic>> _decryptedQueuePayloads = {};
  DateTime? _queueUnlockExpiresAt;
  Timer? _queueUnlockTicker;
  // The signing key recovered as part of the same batch-unwrap as the
  // queue payloads above (unlockQueueForSubmission's normal path) - kept
  // entirely separate from _sessionSigningKey/_session below, on purpose:
  // this one lives only as long as the 5-minute queue-unlock window itself
  // (or until the queue drains, whichever is first, via _lockQueue), never
  // extended into a standing 30-minute capture session. It exists solely
  // so retryPendingAttestations() can sign a resubmission during that
  // window without also being able to authorize a brand-new capture.
  SuiED25519PrivateKey? _queueSigningKey;

  Timer? _sessionTicker;
  bool _isInitializing = true;
  String? _initializationError;
  bool _hasCompletedRegistration = false;
  DeviceRegistrationRecord? _deviceRegistration;
  EmployeeRecord? _employee;
  IdentityRecord? _identity;
  PhotoAttestationClaimRecord? _photoAttestationClaim;
  BiometricBindingRecord? _biometricBinding;
  BiometricGatePayload? _biometricGatePayload;
  SuiED25519PrivateKey? _sessionSigningKey;
  SessionRecord? _session;
  AttestationRecord? _lastAttestation;
  PhotoCaptureRecord? _lastPhotoCapture;
  UploadedFileRecord? _lastUploadedFile;
  List<AttestationRecord> _attestationHistory = const [];
  List<PhotoCaptureRecord> _photoCaptureHistory = const [];
  List<UploadedFileRecord> _uploadedFileHistory = const [];
  Map<String, AttestationChainVerificationRecord> _attestationVerifications =
      const {};
  bool _isRetryingPendingAttestations = false;
  bool _isUnlockingQueueForSubmission = false;
  bool _offlineCaptureForced = false;
  bool _gpsCaptureForcedNull = false;
  Map<String, int> _verificationRetryCounts = const {};
  String? _resetNotice;
  List<ProjectRecord> _projects = const [];
  String? _selectedProjectId;
  PhotoAttestationContractConfig? _photoAttestationConfig;
  bool _requiresLocalDataInitialization = false;
  BigInt? _walletSuiBalanceMist;
  bool _isRefreshingWalletSuiBalance = false;
  SponsorStatus _sponsorStatus = SponsorStatus.disabled;
  bool _hasFetchedSponsorStatus = false;
  bool _isDarkMode = false;

  bool get isInitializing => _isInitializing;
  String? get initializationError => _initializationError;
  bool get hasCompletedRegistration => _hasCompletedRegistration;
  DeviceRegistrationRecord? get deviceRegistration => _deviceRegistration;
  EmployeeRecord? get employee => _employee;
  IdentityRecord? get identity => _identity;
  PhotoAttestationClaimRecord? get photoAttestationClaim =>
      _photoAttestationClaim;
  BiometricBindingRecord? get biometricBinding => _biometricBinding;
  SessionRecord? get session => _session;
  AttestationRecord? get lastAttestation => _lastAttestation;
  PhotoCaptureRecord? get lastPhotoCapture => _lastPhotoCapture;
  UploadedFileRecord? get lastUploadedFile => _lastUploadedFile;
  List<AttestationRecord> get attestationHistory =>
      List.unmodifiable(_attestationHistory);

  /// What this phone's History shows.
  List<AttestationRecord> get ownAttestationHistory => List.unmodifiable(
    _attestationHistory.where((record) => !_isFromOtherDevice(record)),
  );

  /// Records restored from the account's other wallets.
  List<AttestationRecord> get otherDeviceHistory =>
      List.unmodifiable(_attestationHistory.where(_isFromOtherDevice));

  bool _isFromOtherDevice(AttestationRecord record) {
    final own = _identity?.walletAddress.toLowerCase();
    return own != null &&
        record.isRestored &&
        record.walletAddress.toLowerCase() != own;
  }

  List<PhotoCaptureRecord> get photoCaptureHistory =>
      List.unmodifiable(_photoCaptureHistory);
  List<UploadedFileRecord> get uploadedFileHistory =>
      List.unmodifiable(_uploadedFileHistory);
  AttestationChainVerificationRecord? attestationVerificationFor(
    String captureId,
  ) => _attestationVerifications[captureId];
  String? get resetNotice => _resetNotice;
  List<ProjectRecord> get projects => List.unmodifiable(_projects);
  String? get selectedProjectId => selectedProject?.projectId;
  PhotoAttestationContractConfig? get photoAttestationConfig =>
      _photoAttestationConfig;
  bool get requiresLocalDataInitialization => _requiresLocalDataInitialization;
  BigInt? get walletSuiBalanceMist => _walletSuiBalanceMist;
  bool get isRefreshingWalletSuiBalance => _isRefreshingWalletSuiBalance;
  bool get isDarkMode => _isDarkMode;
  double? get walletSuiBalanceSui => _walletSuiBalanceMist == null
      ? null
      : _walletSuiBalanceMist!.toDouble() / 1000000000;
  bool get hasEnoughSuiForAttestation =>
      (_walletSuiBalanceMist ?? BigInt.zero) >=
      BigInt.from(AppConstants.minimumAttestationMistBalance);

  /// True when the domain's sponsor wallet pays attestation network fees,
  /// so the wallet needs no balance and the balance gates/top-up UI don't
  /// apply.
  bool get isAttestationGasSponsored => _sponsorStatus.enabled;

  /// Balance gate for submissions: skipped entirely for sponsored domains.
  bool get _canSubmitAttestation =>
      isAttestationGasSponsored || hasEnoughSuiForAttestation;

  /// Installs registered before the claim record stored the email get it
  /// from the domain backend once, then keep it locally.
  Future<void> _backfillRegisteredEmail() async {
    final claim = _photoAttestationClaim;
    if (claim == null || claim.userEmail.isNotEmpty) {
      return;
    }
    try {
      final email = await _photoAttestationService.fetchRegisteredEmail(
        domain: claim.domain,
        userId: claim.userId,
      );
      if (email == null || _photoAttestationClaim != claim) {
        return;
      }
      final updated = PhotoAttestationClaimRecord(
        domain: claim.domain,
        userId: claim.userId,
        userCapObjectId: claim.userCapObjectId,
        claimTxDigest: claim.claimTxDigest,
        claimedAt: claim.claimedAt,
        userEmail: email.toLowerCase(),
      );
      await _dataControllers.config.savePhotoAttestationClaim(updated);
      _photoAttestationClaim = updated;
      notifyListeners();
    } catch (error) {
      // Offline or backend unreachable: try again next launch.
      debugPrint('[PROFILE] email backfill failed: $error');
    }
  }

  Future<void> refreshSponsorStatus() async {
    final claim = _photoAttestationClaim;
    if (claim == null) {
      return;
    }
    try {
      final status = await _photoAttestationService.fetchSponsorStatus(
        domain: claim.domain,
      );
      _hasFetchedSponsorStatus = true;
      if (status.enabled != _sponsorStatus.enabled ||
          status.sponsorWallet != _sponsorStatus.sponsorWallet) {
        _sponsorStatus = status;
        notifyListeners();
      } else {
        _sponsorStatus = status;
      }
    } catch (error) {
      // Offline or backend unreachable: keep the last known status.
      debugPrint('[SPONSOR] status check failed: $error');
    }
  }

  /// The project new captures are attributed to. While a Trade3 account is
  /// paired this is the synthetic project derived from the chosen payment
  /// schedule (null until one is chosen); otherwise it is the selected local
  /// project. The two kinds never mix: local projects are hidden while
  /// paired and Trade3-derived ones are hidden once unpaired.
  ProjectRecord? get selectedProject {
    final selectedProjectId = _selectedProjectId;
    if (selectedProjectId == null) {
      return null;
    }
    final isTrade3Project = Trade3TargetSelection.isTrade3ProjectId(
      selectedProjectId,
    );
    if (_isTrade3Paired) {
      if (!isTrade3Project ||
          _selectedTrade3Target?.projectId != selectedProjectId) {
        return null;
      }
    } else if (isTrade3Project) {
      return null;
    }

    for (final project in _projects) {
      if (project.projectId == selectedProjectId) {
        return project;
      }
    }
    return null;
  }

  /// Locally created projects (UUID ids) - what the project dropdown and the
  /// Projects tab list when no Trade3 account is paired.
  List<ProjectRecord> get localProjects => _projects
      .where(
        (project) =>
            !Trade3TargetSelection.isTrade3ProjectId(project.projectId),
      )
      .toList(growable: false);

  /// Whether capture may proceed to the review step. Paired users choose
  /// their payment schedule on the review screen, so there is nothing to
  /// create up front.
  bool get hasProjects => _isTrade3Paired || localProjects.isNotEmpty;
  bool get hasIdentity => _identity != null;
  bool get hasClaimedPhotoAttestationUser => _photoAttestationClaim != null;
  bool get isBiometricBound => _biometricBinding != null;
  bool get hasActiveSession => _session?.isActive ?? false;

  int get pendingAttestationCount => _attestationHistory
      .where(
        (record) =>
            record.isAttestationPending || _isRecoverableFailure(record),
      )
      .length;

  /// Verified records whose file has not reached Trade3 yet.
  int get pendingTrade3UploadCount => _attestationHistory
      .where(
        (record) =>
            !record.isAttestationPending &&
            record.trade3UploadStatus?.toUpperCase() == 'PENDING',
      )
      .length;

  bool get pendingAttestationsNeedUnlock =>
      pendingAttestationCount > 0 && !hasActiveSession;

  // Offline-queue at-rest encryption (§7.3): the 5-minute decrypted-queue
  // window, independent of the 30-minute signing session above - see the
  // field comment on _decryptedQueuePayloads.
  bool get isQueueUnlocked {
    final expiresAt = _queueUnlockExpiresAt;
    return expiresAt != null && expiresAt.isAfter(DateTime.now().toUtc());
  }

  bool get queueUnlockNeeded => pendingAttestationCount > 0 && !isQueueUnlocked;

  /// True after an unlink or an expired session, until the next QR scan.
  bool get isAttestationBlocked => _glLinkState.blocksAttestation;

  String get attestationBlockedReason => _glLinkState == GlLinkState.expired
      ? 'Your Trade3 session has expired. $relinkMessage'
      : 'Your Trade3 account is not linked. $relinkMessage';

  /// False only when Trade3 has said the user may not deposit documents.
  bool get canSelectTrade3Target => _trade3CanDeposit != false;

  /// A paired user needs a payment schedule to submit, so without the right
  /// to choose one, capturing is pointless.
  bool get isDepositBlocked => isTrade3Paired && !canSelectTrade3Target;

  bool get isOfflineCaptureForced => _offlineCaptureForced;
  bool get isGpsCaptureForcedNull => _gpsCaptureForcedNull;

  Future<void> setOfflineCaptureForced(bool value) async {
    if (_offlineCaptureForced == value) {
      return;
    }
    _offlineCaptureForced = value;
    await _dataControllers.config.saveOfflineCaptureForced(value);
    notifyListeners();
  }

  Future<void> setGpsCaptureForcedNull(bool value) async {
    if (_gpsCaptureForcedNull == value) {
      return;
    }
    _gpsCaptureForcedNull = value;
    await _dataControllers.config.saveGpsCaptureForcedNull(value);
    notifyListeners();
  }

  Duration get remainingSessionDuration {
    final session = _session;
    if (session == null) {
      return Duration.zero;
    }

    final remaining = session.expiresAt.difference(DateTime.now().toUtc());
    if (remaining.isNegative) {
      return Duration.zero;
    }

    return remaining;
  }

  Future<void> initialize() async {
    _isInitializing = true;
    _initializationError = null;
    notifyListeners();

    try {
      final secureState = await _secureStateService.loadPersistedState();
      _applySecureInitializationState(secureState);
      _isRecoveryKeySavePending = await _secureStateService
          .isRecoveryKeySavePending();
      _wasWalletImported = await _secureStateService.wasWalletImported();
      // Backfill for installs that registered before
      // claimPhotoAttestationUser() started capturing this (or hit a
      // transient device_info_plus failure at that moment) - an already
      // identified device with no stored record yet should still pick one
      // up on its next launch, rather than showing the Profile screen's
      // "unavailable"/"pending registration" placeholders forever.
      if (_identity != null && _deviceRegistration == null) {
        _deviceRegistration = await _secureStateService
            .storeDeviceRegistration();
      }

      await _dataControllers.initialize(secureStorage: _storage);
      _photoAttestationConfig = await _dataControllers.config
          .syncPhotoAttestationContractConfig();
      await _loadDatabaseState();
      // An import linked before the flag existed.
      if (_wasWalletImported &&
          _employee != null &&
          !_employee!.walletRestored) {
        await _dataControllers.employee.markWalletRestored();
        await _reloadEmployee();
      }
      _glLinkState = await _glSession.store.readLinkState();
      _isTrade3Paired = await _trade3TokenStore.read() != null;
      if (_isTrade3Paired) {
        await _restoreTrade3Cache();
        _trade3CanDeposit = await _dataControllers.config
            .loadTrade3CanDeposit();
      }
      _reconcileSelectedProject();
      _startTrade3DeepLinkListening();
      if (_isTrade3Paired) {
        unawaited(syncTrade3Hierarchy());
      }
      unawaited(refreshWalletSuiBalance());
      unawaited(refreshSponsorStatus());
      unawaited(_backfillRegisteredEmail());
      unawaited(checkGlSession());
    } catch (error) {
      _initializationError = 'Application initialization failed: $error';
    } finally {
      _isInitializing = false;
      _syncSessionTicker();
      notifyListeners();
    }
  }

  void toggleTheme() {
    _isDarkMode = !_isDarkMode;
    notifyListeners();
  }

  void setDarkMode(bool isDark) {
    if (_isDarkMode != isDark) {
      _isDarkMode = isDark;
      notifyListeners();
    }
  }

  Future<ActionResult> initializeLocalData() async {
    try {
      await _dataControllers.employee.seedDefaultEmployee();
      _photoAttestationConfig = await _dataControllers.config
          .syncPhotoAttestationContractConfig();
      await _loadDatabaseState();
      unawaited(refreshWalletSuiBalance());
      notifyListeners();
      return const ActionResult.success();
    } catch (error) {
      return ActionResult.failure('Local data initialization failed: $error');
    }
  }

  Future<ActionResult> createIdentity() async {
    if (_identity != null) {
      return const ActionResult.success();
    }

    final result = await _secureStateService.createIdentity();
    if (!result.isSuccess || result.data == null) {
      return _toActionResult(result);
    }

    try {
      _identity = result.data;
      _wasWalletImported = false;
      _isRecoveryKeySavePending = true;
      notifyListeners();
      return const ActionResult.success();
    } catch (error) {
      return ActionResult.failure('Identity generation failed: $error');
    }
  }

  /// Restores the identity from a recovery key, on a device with none yet.
  Future<ActionResult> importIdentity(String recoveryKey) async {
    if (_identity != null) {
      return const ActionResult.failure('This device already has a secure ID.');
    }
    final result = await _secureStateService.importIdentity(recoveryKey);
    if (!result.isSuccess || result.data == null) {
      return _toActionResult(result);
    }
    _identity = result.data;
    _isRecoveryKeySavePending = false;
    _wasWalletImported = true;
    notifyListeners();
    return const ActionResult.success();
  }

  bool _isRecoveryKeySavePending = false;
  bool _wasWalletImported = false;
  bool _isRestoringFiles = false;

  /// Offered for an imported wallet until a restore has succeeded once.
  bool get canRestoreFiles =>
      _hasCompletedRegistration &&
      (_employee?.walletRestored ?? false) &&
      !_employee!.filesRestored;

  /// Onboarding cannot continue until a newly created ID's recovery key has
  /// been confirmed saved.
  bool get mustSaveRecoveryKey =>
      !_hasCompletedRegistration && _isRecoveryKeySavePending;

  Future<void> confirmRecoveryKeySaved() async {
    await _secureStateService.confirmRecoveryKeySaved();
    _isRecoveryKeySavePending = false;
    notifyListeners();
  }

  Future<SecureOperationResult<String>> revealRecoveryKey() {
    return _secureStateService.revealRecoveryKey(
      biometricBinding: _biometricBinding,
      biometricGatePayload: _biometricGatePayload,
    );
  }

  /// Removes an ID that is not registered yet, so another can be restored from
  /// its recovery key. Does nothing once an account is registered.
  Future<void> discardUnregisteredIdentity() async {
    if (_hasCompletedRegistration || _isTrade3Pairing) {
      return;
    }
    await _secureStateService.clearBiometricBindingAndSession(
      biometricBinding: _biometricBinding,
      clearProtectedIdentity: true,
    );
    _clearLocalBiometricSessionState(clearIdentity: true);
    _isRecoveryKeySavePending = false;
    _wasWalletImported = false;
    notifyListeners();
  }

  Future<ActionResult> updatePhotoAttestationConfig({
    required String rpcUrl,
    required String packageId,
    required String registryId,
    required String moduleName,
  }) async {
    final nextConfig = PhotoAttestationContractConfig(
      rpcUrl: rpcUrl.trim(),
      packageId: packageId.trim(),
      registryId: registryId.trim(),
      moduleName: moduleName.trim(),
      updatedAt: DateTime.now().toUtc(),
    );
    if (!nextConfig.isComplete) {
      return const ActionResult.failure(
        'RPC URL, package id, and module name are required.',
      );
    }

    await _dataControllers.config.savePhotoAttestationContractConfig(
      nextConfig,
    );
    _photoAttestationConfig = nextConfig;
    notifyListeners();
    return const ActionResult.success();
  }

  Future<ActionResult> bindBiometrics() async {
    final result = await _secureStateService.bindBiometrics(
      identity: _identity,
    );
    if (!result.isSuccess || result.data == null) {
      return _toActionResult(result);
    }

    _identity = result.data!.identity;
    _biometricBinding = result.data!.biometricBinding;
    _biometricGatePayload = result.data!.biometricGatePayload;
    _sessionSigningKey = null;
    _session = null;
    _syncSessionTicker();
    notifyListeners();
    return const ActionResult.success();
  }

  Future<ActionResult> startSession({
    String? promptTitle,
    String? promptSubtitle,
  }) async {
    if (hasActiveSession) {
      return const ActionResult.success();
    }

    final result = await _secureStateService.startSession(
      identity: _identity,
      biometricBinding: _biometricBinding,
      biometricGatePayload: _biometricGatePayload,
      promptTitle: promptTitle,
      promptSubtitle: promptSubtitle,
    );
    if (result.clearedBiometricBinding) {
      _clearLocalBiometricSessionState();
      notifyListeners();
    }

    if (!result.isSuccess || result.data == null) {
      return _toActionResult(result);
    }

    _sessionSigningKey = result.data!.sessionSigningKey;
    _session = result.data!.session;
    _syncSessionTicker();
    notifyListeners();
    if (pendingAttestationCount > 0) {
      unawaited(retryPendingAttestations());
    }
    return const ActionResult.success();
  }

  Future<void> endSession() async {
    await _secureStateService.endSession();
    _clearLocalSessionState();
    notifyListeners();
  }

  /// Sweeps `PENDING_SUBMISSION` rows oldest-first and resubmits each with
  /// its originally-persisted `captured_at`/connectivity/GPS/reason-hash
  /// fields, per the offline-capture design's submission queue (§7). A
  /// fresh `attested_at` is supplied by the chain wherever the submission
  /// actually lands. No-ops entirely (touches no row) unless a signing
  /// session is already active - a caller that needs one first should raise
  /// the biometric unlock via [startSession] itself, whose success already
  /// triggers this sweep.
  Future<void> retryPendingAttestations() async {
    // The Trade3 pin sweep rides on the same triggers as the Sui queue sweep
    // (resume, connectivity return) but has its own preconditions - it needs
    // only the paired Trade3 tokens, never a biometric unlock - so it runs
    // before the signing-key gate below, which would otherwise starve it on
    // every trigger where no session is active.
    if (isAttestationBlocked) {
      return;
    }
    unawaited(retryPendingTrade3Uploads());
    if (_isRetryingPendingAttestations) {
      return;
    }
    // Either signing key unlocks a resubmission - the 30-minute general
    // session (_sessionSigningKey) or the queue-scoped one recovered by
    // unlockQueueForSubmission's normal path (_queueSigningKey, its own
    // separate 5-minute/until-drained lifecycle - see that field's doc).
    final hasUsableSigningKey =
        (hasActiveSession && _sessionSigningKey != null) ||
        _queueSigningKey != null;
    if (!hasUsableSigningKey) {
      return;
    }

    _isRetryingPendingAttestations = true;
    try {
      final pending =
          _attestationHistory
              .where(
                (record) =>
                    record.isAttestationPending ||
                    _isRecoverableFailure(record),
              )
              .toList()
            ..sort((a, b) => a.capturedAt.compareTo(b.capturedAt));
      if (pending.isEmpty) {
        return;
      }

      // Capture time skips this check entirely (balance can't be verified
      // offline - see persistCaptureWithMetadata/persistFileWithMetadata).
      // A retry is only ever attempted once we're back online, so check the
      // real, current balance here first rather than spending a doomed
      // transaction attempt and letting the chain reject it - and record
      // *why* on every affected row, not just leave it silently pending.
      // Sponsored domains pay the fee centrally, so no balance is needed.
      await refreshSponsorStatus();
      if (!isAttestationGasSponsored) {
        await refreshWalletSuiBalance(force: true);
      }
      if (!_canSubmitAttestation) {
        final insufficientBalanceMessage =
            'Your balance needs at least ${AppConstants.minimumAttestationSuiBalance.toStringAsFixed(3)} before submitting for verification. Add funds and try again.';
        for (final record in pending) {
          await _updateAttestationRecord(
            record,
            suiSubmissionStatus: 'PENDING_SUBMISSION',
            suiErrorMessage: insufficientBalanceMessage,
          );
        }
        notifyListeners();
        return;
      }

      for (final record in pending) {
        final signingKey =
            (hasActiveSession ? _sessionSigningKey : null) ?? _queueSigningKey;
        if (signingKey == null) {
          break;
        }

        // Offline-queue at-rest encryption (§7.3): a row that took the
        // offline/forced-offline path has its submission-relevant fields
        // blanked in `record` itself (migrations.dart's version-13
        // migration) - the real values only exist in
        // _decryptedQueuePayloads, populated by unlockQueueForSubmission().
        // A row with no entry there yet (5-minute window lapsed, or it was
        // queued after the last unlock) is left untouched rather than
        // misfiled as failed - the same no-op treatment already given to a
        // missing signing key above.
        AttestationRecord? decryptedRecord;
        if (record.isEncryptedAtRest) {
          final decryptedPayload = _decryptedQueuePayloads[record.captureId];
          if (decryptedPayload == null) {
            debugPrint(
              '$_queueEncryptionLogTag[${record.captureId}] submit_attempted=skipped reason=not_unlocked',
            );
            continue;
          }
          decryptedRecord = _rehydrateFromDecryptedPayload(
            record,
            decryptedPayload,
          );
        }

        debugPrint(
          '$_queueEncryptionLogTag[${record.captureId}] submit_attempted encrypted=${record.isEncryptedAtRest}',
        );
        final updated = record.isFile
            ? await _submitFileAttestation(
                record,
                sessionSigningKey: signingKey,
                projectId:
                    decryptedRecord?.attestedProjectId ??
                    record.attestedProjectId,
                decryptedRecord: decryptedRecord,
              )
            : await _submitPhotoAttestation(
                record,
                sessionSigningKey: signingKey,
                gpsLabel:
                    decryptedRecord?.capturedGpsLabel ??
                    record.capturedGpsLabel,
                altitudeLabel:
                    decryptedRecord?.capturedAltitudeLabel ??
                    record.capturedAltitudeLabel,
                projectId:
                    decryptedRecord?.attestedProjectId ??
                    record.attestedProjectId,
                decryptedRecord: decryptedRecord,
              );
        debugPrint(
          '$_queueEncryptionLogTag[${record.captureId}] submit_result=${updated.suiSubmissionStatus}',
        );

        final seededVerification = _seedVerificationFor(updated);
        _attestationVerifications = {
          ..._attestationVerifications,
          updated.captureId: seededVerification,
        };
        notifyListeners();
        if (updated.isAttestationAnchored && !seededVerification.isVerified) {
          unawaited(verifyAttestationOnChain(updated));
        }
      }

      // §7.3's "after the last pending submission is gone, destroy any
      // decrypted in-memory data" - don't wait out the rest of the 5-minute
      // window once there's nothing left it would be protecting.
      if ((_decryptedQueuePayloads.isNotEmpty || _queueSigningKey != null) &&
          pendingAttestationCount == 0) {
        _lockQueue(reason: 'queue_drained');
      }
    } finally {
      _isRetryingPendingAttestations = false;
    }
  }

  // Sentinel id for the raw signing key's slot in the same batch-unwrap
  // call as the queued rows (see unlockQueueForSubmission) - distinct from
  // any real captureId, which is always a numeric microsecond timestamp.
  static const String _signingKeyBatchId = '__signing_key__';

  /// Offline-queue at-rest encryption (§7.3, intentionally modified): the
  /// single entry point for the "unlock to submit" CTA and the reconnect
  /// notification tap. The raw Sui signing key is wrapped with the same
  /// RSA capture-wrap key as every queued row's data key
  /// (`GraniteLakeSecureStateService.wrapAndPersistSigningKeyForQueue`), so
  /// the normal case below is a *single* biometric prompt covering both -
  /// not a separate `startSession()` call plus a separate queue unlock.
  ///
  /// Migration path: a device that bound biometrics before this existed
  /// (or has simply never unlocked the queue before) has no wrapped
  /// signing key on file yet. That one time only, this falls back to the
  /// original two-prompt flow (start the general session the old way,
  /// unwrap the queue separately) and wraps+persists the key for next
  /// time, so every unlock after this one - on this device - is
  /// single-prompt.
  Future<ActionResult> unlockQueueForSubmission() async {
    // Without this guard, a double-tap on the "unlock" CTA (or a
    // notification tap landing while the CTA is already mid-flight) fires
    // two concurrent native unwrapCaptureDataKeys batches for the same
    // rows - observed on-device as two interleaved "unlock_requested"
    // calls racing a single BiometricPrompt/CryptoObject, which is not a
    // supported usage and produces spurious native failures.
    if (isAttestationBlocked) {
      return ActionResult.failure(attestationBlockedReason);
    }
    if (_isUnlockingQueueForSubmission) {
      return const ActionResult.success();
    }
    _isUnlockingQueueForSubmission = true;
    try {
      final encryptedPending =
          _attestationHistory
              .where(
                (record) =>
                    (record.isAttestationPending ||
                        _isRecoverableFailure(record)) &&
                    record.isEncryptedAtRest,
              )
              .toList()
            ..sort((a, b) => a.capturedAt.compareTo(b.capturedAt));

      final wrappedSigningKeyBase64 = await _secureStateService
          .readQueueWrappedSigningKey();

      if (wrappedSigningKeyBase64 == null) {
        return _unlockQueueViaMigrationFallback(encryptedPending);
      }

      if (encryptedPending.isEmpty) {
        // Nothing queued right now - no reason to prompt for nothing.
        return const ActionResult.success();
      }

      final captureIds = [
        ...encryptedPending.map((record) => record.captureId),
        _signingKeyBatchId,
      ];
      final wrappedKeys = [
        ...encryptedPending.map((record) => record.wrappedDataKey ?? ''),
        wrappedSigningKeyBase64,
      ];

      debugPrint(
        '$_queueEncryptionLogTag unlock_requested batch_size=${captureIds.length} '
        '(includes signing key)',
      );
      final Map<String, Uint8List?> unwrapped;
      try {
        unwrapped = await _captureEncryptionService.unwrapDataKeys(
          captureIds: captureIds,
          wrappedKeysBase64: wrappedKeys,
        );
      } catch (error) {
        debugPrint(
          '$_queueEncryptionLogTag batch_unwrap_result=error error=$error',
        );
        return ActionResult.failure('Could not unlock queued captures: $error');
      }

      final signingKeyBytes = unwrapped[_signingKeyBatchId];
      if (signingKeyBytes == null) {
        debugPrint('$_queueEncryptionLogTag signing_key_unwrap_result=failed');
        return const ActionResult.failure(
          'Your secure signing key could not be unlocked. Try again.',
        );
      }
      final SuiED25519PrivateKey signingKey;
      try {
        signingKey = _secureStateService.restoreSuiPrivateKey(
          utf8.decode(signingKeyBytes),
        );
      } finally {
        signingKeyBytes.fillRange(0, signingKeyBytes.length, 0);
      }
      debugPrint('$_queueEncryptionLogTag signing_key_unwrap_result=ok');

      // Deliberately NOT the general 30-minute session
      // (_sessionSigningKey/_session) - this key is scoped to the same
      // 5-minute/until-drained window as the decrypted queue payloads
      // (_queueSigningKey's field doc), so it never authorizes a brand-new
      // capture, and _lockQueue destroys it the same moment it destroys
      // everything else this unlock produced.
      _queueSigningKey = signingKey;
      notifyListeners();

      return _decryptAndSubmitQueue(encryptedPending, preUnwrapped: unwrapped);
    } finally {
      _isUnlockingQueueForSubmission = false;
    }
  }

  /// One-time-per-device fallback for [unlockQueueForSubmission] when no
  /// RSA-wrapped signing key is on file yet - see that method's doc
  /// comment. Two prompts this once; wraps the key for next time.
  Future<ActionResult> _unlockQueueViaMigrationFallback(
    List<AttestationRecord> encryptedPending,
  ) async {
    if (!hasActiveSession) {
      final sessionResult = await startSession();
      if (!sessionResult.isSuccess) {
        return sessionResult;
      }
    }
    final signingKey = _sessionSigningKey;
    if (signingKey == null) {
      return const ActionResult.failure(
        'Your secure signing key is locked. Start a new session.',
      );
    }

    // Fire-and-forget: failing to wrap-for-next-time shouldn't block this
    // unlock from proceeding with the queue it already has a valid key
    // for.
    unawaited(
      _secureStateService
          .wrapAndPersistSigningKeyForQueue(signingKey.toSuiPrivateKey())
          .then(
            (_) => debugPrint(
              '$_queueEncryptionLogTag signing_key_wrapped_for_next_unlock',
            ),
          )
          .catchError(
            (Object error) => debugPrint(
              '$_queueEncryptionLogTag signing_key_wrap_failed error=$error',
            ),
          ),
    );

    if (encryptedPending.isEmpty) {
      // startSession() above already triggered retryPendingAttestations()
      // on success for any unencrypted pending rows.
      return const ActionResult.success();
    }
    return _decryptAndSubmitQueue(encryptedPending);
  }

  /// Shared tail of both [unlockQueueForSubmission] paths: unwraps (unless
  /// already unwrapped as part of a combined batch) and decrypts every
  /// row's payload, starts the 5-minute queue-unlock window, and runs the
  /// existing retry sweep. The decrypted cache this populates is destroyed
  /// after that window elapses or once the queue drains, whichever comes
  /// first - see [_lockQueue].
  Future<ActionResult> _decryptAndSubmitQueue(
    List<AttestationRecord> encryptedPending, {
    Map<String, Uint8List?>? preUnwrapped,
  }) async {
    Map<String, Uint8List?> unwrapped;
    if (preUnwrapped != null) {
      unwrapped = preUnwrapped;
    } else {
      final captureIds = encryptedPending
          .map((record) => record.captureId)
          .toList();
      final wrappedKeys = encryptedPending
          .map((record) => record.wrappedDataKey ?? '')
          .toList();
      debugPrint(
        '$_queueEncryptionLogTag unlock_requested batch_size=${captureIds.length}',
      );
      try {
        unwrapped = await _captureEncryptionService.unwrapDataKeys(
          captureIds: captureIds,
          wrappedKeysBase64: wrappedKeys,
        );
      } catch (error) {
        debugPrint(
          '$_queueEncryptionLogTag batch_unwrap_result=error error=$error',
        );
        return ActionResult.failure('Could not unlock queued captures: $error');
      }
    }

    for (final record in encryptedPending) {
      final dataKey = unwrapped[record.captureId];
      if (dataKey == null) {
        await _markTamperDetected(record);
        continue;
      }
      try {
        final decryptedJson = await _captureEncryptionService.decryptPayload(
          captureId: record.captureId,
          ciphertextBase64: record.encryptedPayload!,
          ivBase64: record.payloadIv!,
          dataKeyBytes: dataKey,
        );
        _decryptedQueuePayloads[record.captureId] = decryptedJson;
      } on PayloadTamperedException {
        await _markTamperDetected(record);
      }
    }

    _queueUnlockExpiresAt = DateTime.now().toUtc().add(
      const Duration(minutes: AppConstants.queueUnlockDurationMinutes),
    );
    _syncQueueUnlockTicker();
    notifyListeners();

    await retryPendingAttestations();
    return const ActionResult.success();
  }

  Future<void> _markTamperDetected(AttestationRecord record) async {
    debugPrint(
      '$_queueEncryptionLogTag[${record.captureId}] payload_decrypt_result=tamper_detected',
    );
    await _updateAttestationRecord(
      record,
      suiSubmissionStatus: 'TAMPER_DETECTED',
      suiErrorMessage:
          "This capture's stored data failed its integrity check and cannot be resubmitted.",
    );
    notifyListeners();
  }

  /// Rebuilds the submission-relevant fields a decrypted payload carries
  /// (§7.3) onto a lightweight stand-in [AttestationRecord] used only for
  /// reading at submission time - `record` itself (the persisted row)
  /// keeps its blanked plaintext columns unless/until
  /// `_updateAttestationRecord` declassifies it on a successful anchor.
  AttestationRecord _rehydrateFromDecryptedPayload(
    AttestationRecord record,
    Map<String, dynamic> decryptedPayload,
  ) {
    final proofPayloadJson =
        decryptedPayload['proofPayload'] as Map<String, dynamic>? ??
        const <String, dynamic>{};
    return AttestationRecord(
      captureId: record.captureId,
      capturedAt: record.capturedAt,
      submittedAt: record.submittedAt,
      imagePath: record.imagePath,
      imageSha256: decryptedPayload['imageSha256'] as String? ?? '',
      signatureBase64: decryptedPayload['signatureBase64'] as String? ?? '',
      walletAddress: record.walletAddress,
      publicKeyHex: record.publicKeyHex,
      proofPayload: AttestationProofPayload.fromJson(proofPayloadJson),
      suiTxDigest: record.suiTxDigest,
      suiObjectId: record.suiObjectId,
      suiSubmissionStatus: record.suiSubmissionStatus,
      suiErrorMessage: record.suiErrorMessage,
      projectId: record.projectId,
      tags: record.tags,
      note: record.note,
      assetType: record.assetType,
      fileName: record.fileName,
      mimeType: record.mimeType,
      fileSizeBytes: record.fileSizeBytes,
      fileExtension: record.fileExtension,
      previewKind: record.previewKind,
      storageMode: record.storageMode,
      isOnline: decryptedPayload['isOnline'] as bool? ?? true,
      isForcedOffline: decryptedPayload['isForcedOffline'] as bool? ?? false,
      internetNullReason: decryptedPayload['internetNullReason'] as String?,
      internetNullReasonHash:
          decryptedPayload['internetNullReasonHash'] as String?,
      hasGps: decryptedPayload['hasGps'] as bool? ?? true,
      isGpsForcedNull: decryptedPayload['isGpsForcedNull'] as bool? ?? false,
      gpsNullReason: decryptedPayload['gpsNullReason'] as String?,
      gpsNullReasonHash: decryptedPayload['gpsNullReasonHash'] as String?,
      submissionAttemptCount: record.submissionAttemptCount,
      lastAttemptAt: record.lastAttemptAt,
      encryptedPayload: record.encryptedPayload,
      payloadIv: record.payloadIv,
      wrappedDataKey: record.wrappedDataKey,
    );
  }

  Future<void> dismissResetNotice() async {
    if (_resetNotice == null) {
      return;
    }

    _resetNotice = null;
    await _secureStateService.dismissResetNotice();
    notifyListeners();
  }

  Future<void> resetForBiometricInvalidation() async {
    await _resetAppState(GraniteLakeSecureStateService.biometricChangedMessage);
  }

  /// Deletes the account on the server, then wipes this phone. Nothing local
  /// is removed unless the server confirms. Other phones keep their files and
  /// are only signed out.
  Future<ActionResult> deleteAccount() async {
    final claim = _photoAttestationClaim;
    final identity = _identity;
    if (claim == null || identity == null) {
      return const ActionResult.failure('Link your account first.');
    }
    // Wiping would lose evidence that was never verified.
    if (pendingAttestationCount > 0) {
      return const ActionResult.failure(
        'Submit your pending captures before deleting your account.',
      );
    }

    final hadActiveSession = hasActiveSession;
    try {
      if (!hadActiveSession) {
        final unlock = await startSession(
          promptTitle: 'Confirm account deletion',
          promptSubtitle: 'Verify biometrics to delete your account.',
        );
        if (!unlock.isSuccess) {
          return unlock;
        }
      }
      final signingKey = _sessionSigningKey;
      if (signingKey == null) {
        return const ActionResult.failure(
          'Your secure signing key is locked. Try again.',
        );
      }
      final wallet = identity.walletAddress.toLowerCase();
      final nonce = await _glSession.requestChallenge(
        domain: claim.domain,
        userWallet: wallet,
      );
      final signature = SuiEd25519Account(signingKey)
          .signPersonalMessage(utf8.encode('delete:$wallet:$nonce'))
          .toVariantBcsBase64();
      await _glSession.deleteAccount(
        domain: claim.domain,
        userWallet: wallet,
        nonce: nonce,
        signature: signature,
      );
    } on GlSessionException catch (error) {
      // The challenge step words its failures for linking.
      return ActionResult.failure(
        error.code == 'invalid_token'
            ? error.userMessage
            : "Couldn't delete your account. Check your connection and try again.",
      );
    } catch (error) {
      debugPrint('[Delete] account deletion failed: ${error.runtimeType}');
      return const ActionResult.failure(
        "Couldn't delete your account. Check your connection and try again.",
      );
    } finally {
      if (!hadActiveSession) {
        await endSession();
      }
    }

    await _dropTrade3Session();
    await _resetAppState(GraniteLakeSecureStateService.accountDeletedMessage);
    return const ActionResult.success();
  }

  Future<void> _resetAppState(String notice) async {
    await _secureStateService.resetApplicationState(
      biometricBinding: _biometricBinding,
      notice: notice,
    );
    // resetApplicationState deletes its own secure-storage keys; the Trade3
    // tokens are stored under separate keys and must be unlinked explicitly.
    await _trade3TokenStore.clear();
    await _glSession.store.clear();
    _glLinkState = GlLinkState.never;
    _trade3CanDeposit = null;
    await _captureWorkflowService.clearCaptureArtifacts();
    _clearLocalBiometricSessionState(clearIdentity: true);
    _isRecoveryKeySavePending = false;
    _wasWalletImported = false;

    _hasCompletedRegistration = false;
    _deviceRegistration = null;
    _employee = null;
    _photoAttestationClaim = null;
    _lastAttestation = null;
    _lastPhotoCapture = null;
    _lastUploadedFile = null;
    _attestationHistory = const [];
    _photoCaptureHistory = const [];
    _uploadedFileHistory = const [];
    _attestationVerifications = const {};
    _verificationRetryCounts = const {};
    _projects = const [];
    _selectedProjectId = null;
    _photoAttestationConfig = null;
    _requiresLocalDataInitialization = true;
    _resetNotice = notice;
    _walletSuiBalanceMist = null;
    _isRefreshingWalletSuiBalance = false;
    _offlineCaptureForced = false;
    _gpsCaptureForcedNull = false;
    _isTrade3Paired = false;
    _trade3Hierarchy = null;
    _trade3HierarchySyncedAt = null;
    _trade3SyncError = null;
    _pendingTrade3PairingCode = null;
    _pendingLinkTarget = null;
    _selectedTrade3Target = null;

    await _dataControllers.photoCapture.clear();
    await _dataControllers.uploadedFile.clear();
    await _dataControllers.project.clear();
    await _dataControllers.employee.clear();
    await _dataControllers.config.clear();
    notifyListeners();
  }

  Future<AttestationActionResult> persistCapture(
    String temporaryImagePath,
  ) async {
    return persistCaptureWithMetadata(temporaryImagePath);
  }

  Future<ActionResult> createProject({
    String? projectId,
    required String title,
  }) async {
    final normalizedTitle = title.trim();
    if (normalizedTitle.isEmpty) {
      return const ActionResult.failure('Project title is required.');
    }
    final requestedProjectId = projectId?.trim().toLowerCase();
    final normalizedProjectId =
        requestedProjectId == null || requestedProjectId.isEmpty
        ? _generateProjectId(normalizedTitle)
        : requestedProjectId;
    if (!_uuidPattern.hasMatch(normalizedProjectId)) {
      return const ActionResult.failure(
        'Project ID must be a standard UUID v4.',
      );
    }
    final duplicateId = _projects.any(
      (project) => project.projectId == normalizedProjectId,
    );
    if (duplicateId) {
      return const ActionResult.failure('That project ID already exists.');
    }
    final duplicateTitle = _projects.any(
      (project) => project.title.toLowerCase() == normalizedTitle.toLowerCase(),
    );
    if (duplicateTitle) {
      return const ActionResult.failure('That project title already exists.');
    }

    final project = ProjectRecord(
      projectId: normalizedProjectId,
      title: normalizedTitle,
      createdAt: DateTime.now().toUtc(),
    );

    _projects = [..._projects, project]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    _selectedProjectId = project.projectId;
    await _dataControllers.project.saveProject(project.toJson());
    await _persistSelectedProject();
    notifyListeners();
    return const ActionResult.success();
  }

  Future<void> selectProject(String? projectId) async {
    final normalizedProjectId = projectId?.trim();
    if (normalizedProjectId == null || normalizedProjectId.isEmpty) {
      _selectedProjectId = null;
      await _persistSelectedProject();
      notifyListeners();
      return;
    }

    final exists = localProjects.any(
      (project) => project.projectId == normalizedProjectId,
    );
    if (!exists) {
      return;
    }

    if (_selectedProjectId == normalizedProjectId) {
      return;
    }

    _selectedProjectId = normalizedProjectId;
    await _persistSelectedProject();
    notifyListeners();
  }

  Future<void> refreshWalletSuiBalance({bool force = false}) async {
    final identity = _identity;
    final config = _photoAttestationConfig;
    if (identity == null || config == null || !config.isComplete) {
      if (_walletSuiBalanceMist != null) {
        _walletSuiBalanceMist = null;
        notifyListeners();
      }
      return;
    }
    if (_isRefreshingWalletSuiBalance && !force) {
      return;
    }

    _isRefreshingWalletSuiBalance = true;
    notifyListeners();
    try {
      _walletSuiBalanceMist = await _photoAttestationService
          .getWalletSuiBalanceMist(
            config: config,
            walletAddress: identity.walletAddress,
          );
    } catch (_) {
      if (force) {
        _walletSuiBalanceMist = null;
      }
    } finally {
      _isRefreshingWalletSuiBalance = false;
      notifyListeners();
    }
  }

  Future<AttestationActionResult> persistCaptureWithMetadata(
    String temporaryImagePath, {
    String? projectId,
    List<String> tags = const <String>[],
    String? note,
    DateTime? capturedAtUtc,
    DateTime? submittedAtUtc,
    String? buildLabel,
    String? gpsLabel,
    String? altitudeLabel,
    String? cameraLabel,
    String? cameraDetailsLabel,
    void Function(AttestationSubmissionProgress progress)? onProgress,
    bool isOnline = true,
    bool isForcedOffline = false,
    String? internetNullReason,
    bool hasGps = true,
    bool isGpsForcedNull = false,
    String? gpsNullReason,
    String? trade3MasterContractId,
    String? trade3TransactionId,
    String? trade3PaymentScheduleId,
  }) async {
    await _endExpiredSession();
    if (isAttestationBlocked) {
      return AttestationActionResult.failure(attestationBlockedReason);
    }
    final identity = _identity;
    final session = _session;
    final sessionSigningKey = _sessionSigningKey;
    if (identity == null) {
      return const AttestationActionResult.failure(
        'Device identity is unavailable.',
      );
    }
    if (session == null || !session.isActive) {
      await endSession();
      return const AttestationActionResult.failure(
        'Your photo is not saved yet. Tap SAVE CAPTURE and unlock with your '
        'biometrics.',
      );
    }
    if (sessionSigningKey == null) {
      await endSession();
      return const AttestationActionResult.failure(
        'Your secure signing key is locked. Start a new session.',
      );
    }
    // gps/altitude are only mandatory when a fix was actually available
    // (hasGps) - offline-capture design doc §4a makes GPS optional the same
    // way connectivity is.
    final missingFields = <String>[
      if (capturedAtUtc == null) 'captured_at',
      if (submittedAtUtc == null) 'submitted_at',
      if (hasGps && (gpsLabel == null || gpsLabel.trim().isEmpty)) 'gps',
      if (hasGps && (altitudeLabel == null || altitudeLabel.trim().isEmpty))
        'altitude',
      if (projectId == null || projectId.trim().isEmpty) 'project_id',
    ];
    if (missingFields.isNotEmpty) {
      return AttestationActionResult.failure(
        'Capture submission failed. Missing required fields: ${missingFields.join(', ')}.',
      );
    }
    // Reads whatever balance is already cached rather than forcing a fresh
    // RPC read, so local persistence doesn't depend on live connectivity
    // (offline-capture design doc §6) - the real check still runs at actual
    // submission time via _submitPhotoAttestation. Skipped entirely when
    // this capture won't attempt a live submission anyway (offline, or
    // forced offline): the cached balance can't be verified without a
    // network call, and a device that's never been online yet (so nothing
    // has ever populated the cache) must not be permanently blocked from
    // queuing an offline capture just because the cache defaults to zero.
    final willAttemptLiveSubmission = isOnline && !isForcedOffline;
    if (willAttemptLiveSubmission && !_hasFetchedSponsorStatus) {
      await refreshSponsorStatus();
    }
    if (willAttemptLiveSubmission && !_canSubmitAttestation) {
      return AttestationActionResult.failure(
        'Your balance needs at least ${AppConstants.minimumAttestationSuiBalance.toStringAsFixed(3)} before submitting for verification. Add funds and try again.',
      );
    }

    final result = await _captureWorkflowService.persistCapture(
      photoCaptureDataController: _dataControllers.photoCapture,
      identity: identity,
      session: session,
      sessionSigningKey: sessionSigningKey,
      temporaryImagePath: temporaryImagePath,
      projectId: projectId,
      tags: tags,
      note: note,
      capturedAtUtc: capturedAtUtc,
      submittedAtUtc: submittedAtUtc,
      buildLabel: buildLabel,
      gpsLabel: gpsLabel,
      altitudeLabel: altitudeLabel,
      cameraLabel: cameraLabel,
      cameraDetailsLabel: cameraDetailsLabel,
      onProgress: onProgress,
      isOnline: isOnline,
      isForcedOffline: isForcedOffline,
      internetNullReason: internetNullReason,
      hasGps: hasGps,
      isGpsForcedNull: isGpsForcedNull,
      gpsNullReason: gpsNullReason,
      trade3MasterContractId: trade3MasterContractId,
      trade3TransactionId: trade3TransactionId,
      trade3PaymentScheduleId: trade3PaymentScheduleId,
    );
    if (!result.isSuccess || result.record == null) {
      return result;
    }

    onProgress?.call(
      AttestationSubmissionProgress(
        stage: AttestationSubmissionStage.submittingToChain,
        state: AttestationSubmissionStageState.active,
        message: (isOnline && !isForcedOffline)
            ? 'Submitting your capture for verification.'
            : 'Queuing the capture for submission once connectivity returns.',
      ),
    );
    // Not effectively online (either no connectivity, or the crew forced
    // offline mode despite having it) - skip the doomed network round trip
    // here, at the *initial* attempt only. This must never be decided from
    // the record's own persisted isOnline/isForcedOffline on a later retry
    // attempt (retryPendingAttestations() calls _submitPhotoAttestation
    // directly for exactly that reason) - those fields describe conditions
    // at capture time, which by definition no longer hold once a retry is
    // actually happening, and gating on them there made a queued row
    // permanently unretryable.
    final record = (isOnline && !isForcedOffline)
        ? await _submitPhotoAttestation(
            result.record!,
            sessionSigningKey: sessionSigningKey,
            gpsLabel: gpsLabel,
            altitudeLabel: altitudeLabel,
            projectId: projectId,
          )
        : await _updateAttestationRecord(
            result.record!,
            suiObjectId: _photoAttestationClaim?.userCapObjectId,
            suiSubmissionStatus: 'PENDING_SUBMISSION',
            suiErrorMessage: '',
          );
    final submissionFailed = record.normalizedSuiSubmissionStatus.startsWith(
      'FAILED',
    );
    final submissionQueued =
        record.normalizedSuiSubmissionStatus == 'PENDING_SUBMISSION';
    onProgress?.call(
      AttestationSubmissionProgress(
        stage: AttestationSubmissionStage.submittingToChain,
        state: submissionFailed
            ? AttestationSubmissionStageState.failed
            : AttestationSubmissionStageState.completed,
        message: submissionFailed
            ? _attestationSubmissionFailureMessage(record)
            : submissionQueued
            ? 'Queued locally - will submit automatically once connectivity returns.'
            : 'Verification record accepted.',
      ),
    );
    final pinnedRecord = await _uploadToTrade3WithProgress(record, onProgress);
    onProgress?.call(
      const AttestationSubmissionProgress(
        stage: AttestationSubmissionStage.refreshingHistory,
        state: AttestationSubmissionStageState.active,
        message: 'Updating your records.',
      ),
    );
    final photoRecord = PhotoCaptureRecord.fromAttestationRecord(pinnedRecord);
    _lastAttestation = pinnedRecord;
    _lastPhotoCapture = photoRecord;
    _photoCaptureHistory = [
      photoRecord,
      ..._photoCaptureHistory.where(
        (item) => item.photoCaptureId != photoRecord.photoCaptureId,
      ),
    ]..sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
    _syncAttestationHistory();
    final seededVerification = _seedVerificationFor(record);
    _attestationVerifications = {
      ..._attestationVerifications,
      record.captureId: seededVerification,
    };
    notifyListeners();
    if (record.isAttestationAnchored && !seededVerification.isVerified) {
      unawaited(verifyAttestationOnChain(record));
    }
    onProgress?.call(
      const AttestationSubmissionProgress(
        stage: AttestationSubmissionStage.refreshingHistory,
        state: AttestationSubmissionStageState.completed,
        message: 'Local history updated.',
      ),
    );
    return AttestationActionResult.success(pinnedRecord);
  }

  Future<AttestationActionResult> persistFileWithMetadata({
    required String sourceFilePath,
    required String sourceFileName,
    required int fileSizeBytes,
    required String mimeType,
    String? projectId,
    List<String> tags = const <String>[],
    String? note,
    DateTime? capturedAtUtc,
    DateTime? submittedAtUtc,
    String? buildLabel,
    void Function(AttestationSubmissionProgress progress)? onProgress,
    bool isOnline = true,
    bool isForcedOffline = false,
    String? internetNullReason,
    String? trade3MasterContractId,
    String? trade3TransactionId,
    String? trade3PaymentScheduleId,
  }) async {
    await _endExpiredSession();
    if (isAttestationBlocked) {
      return AttestationActionResult.failure(attestationBlockedReason);
    }
    final identity = _identity;
    final session = _session;
    final sessionSigningKey = _sessionSigningKey;
    final claim = _photoAttestationClaim;
    if (identity == null) {
      return const AttestationActionResult.failure(
        'Device identity is unavailable.',
      );
    }
    if (session == null || !session.isActive) {
      await endSession();
      return const AttestationActionResult.failure(
        'Your file is not submitted yet. Tap ATTEST_FILE and unlock with your '
        'biometrics. If you go back, you will have to select it again.',
      );
    }
    if (sessionSigningKey == null) {
      await endSession();
      return const AttestationActionResult.failure(
        'Your secure signing key is locked. Start a new session.',
      );
    }
    if (claim == null) {
      return const AttestationActionResult.failure(
        'Register your account before uploading a file for verification.',
      );
    }

    final missingFields = <String>[
      if (sourceFilePath.trim().isEmpty) 'file_path',
      if (sourceFileName.trim().isEmpty) 'file_name',
      if (fileSizeBytes <= 0) 'file_size_bytes',
      if (mimeType.trim().isEmpty) 'mime_type',
      if (capturedAtUtc == null) 'captured_at',
      if (submittedAtUtc == null) 'submitted_at',
      if (projectId == null || projectId.trim().isEmpty) 'project_id',
    ];
    if (missingFields.isNotEmpty) {
      return AttestationActionResult.failure(
        'File verification failed. Missing required fields: ${missingFields.join(', ')}.',
      );
    }

    // Reads whatever balance is already cached rather than forcing a fresh
    // RPC read, and skipped entirely when offline - see the matching
    // comment in persistCaptureWithMetadata.
    final willAttemptLiveSubmission = isOnline && !isForcedOffline;
    if (willAttemptLiveSubmission && !_hasFetchedSponsorStatus) {
      await refreshSponsorStatus();
    }
    if (willAttemptLiveSubmission && !_canSubmitAttestation) {
      return AttestationActionResult.failure(
        'Your balance needs at least ${AppConstants.minimumAttestationSuiBalance.toStringAsFixed(3)} before submitting for verification. Add funds and try again.',
      );
    }

    final result = await _captureWorkflowService.persistFile(
      uploadedFileDataController: _dataControllers.uploadedFile,
      identity: identity,
      session: session,
      sessionSigningKey: sessionSigningKey,
      sourceFilePath: sourceFilePath,
      sourceFileName: sourceFileName,
      mimeType: mimeType,
      fileSizeBytes: fileSizeBytes,
      projectId: projectId,
      tags: tags,
      note: note,
      capturedAtUtc: capturedAtUtc,
      submittedAtUtc: submittedAtUtc,
      buildLabel: buildLabel,
      domain: claim.domain,
      onProgress: onProgress,
      isOnline: isOnline,
      isForcedOffline: isForcedOffline,
      internetNullReason: internetNullReason,
      trade3MasterContractId: trade3MasterContractId,
      trade3TransactionId: trade3TransactionId,
      trade3PaymentScheduleId: trade3PaymentScheduleId,
    );
    if (!result.isSuccess || result.record == null) {
      return result;
    }

    onProgress?.call(
      AttestationSubmissionProgress(
        stage: AttestationSubmissionStage.submittingToChain,
        state: AttestationSubmissionStageState.active,
        message: (isOnline && !isForcedOffline)
            ? 'Submitting your file for verification.'
            : 'Queuing the file for submission once connectivity returns.',
      ),
    );
    // See the matching comment in persistCaptureWithMetadata - this skip
    // belongs only at the initial attempt, never inside
    // _submitFileAttestation itself.
    final record = (isOnline && !isForcedOffline)
        ? await _submitFileAttestation(
            result.record!,
            sessionSigningKey: sessionSigningKey,
            projectId: projectId,
          )
        : await _updateAttestationRecord(
            result.record!,
            suiObjectId: _photoAttestationClaim?.userCapObjectId,
            suiSubmissionStatus: 'PENDING_SUBMISSION',
            suiErrorMessage: '',
          );
    final submissionFailed = record.normalizedSuiSubmissionStatus.startsWith(
      'FAILED',
    );
    final submissionQueued =
        record.normalizedSuiSubmissionStatus == 'PENDING_SUBMISSION';
    onProgress?.call(
      AttestationSubmissionProgress(
        stage: AttestationSubmissionStage.submittingToChain,
        state: submissionFailed
            ? AttestationSubmissionStageState.failed
            : AttestationSubmissionStageState.completed,
        message: submissionFailed
            ? _attestationSubmissionFailureMessage(record)
            : submissionQueued
            ? 'Queued locally - will submit automatically once connectivity returns.'
            : 'File verification record accepted.',
      ),
    );
    final pinnedRecord = await _uploadToTrade3WithProgress(record, onProgress);
    onProgress?.call(
      const AttestationSubmissionProgress(
        stage: AttestationSubmissionStage.refreshingHistory,
        state: AttestationSubmissionStageState.active,
        message: 'Updating your records.',
      ),
    );
    final uploadedFile = UploadedFileRecord.fromAttestationRecord(pinnedRecord);
    _lastAttestation = pinnedRecord;
    _lastUploadedFile = uploadedFile;
    _uploadedFileHistory = [
      uploadedFile,
      ..._uploadedFileHistory.where(
        (item) => item.uploadedFileId != uploadedFile.uploadedFileId,
      ),
    ]..sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
    _syncAttestationHistory();
    final seededVerification = _seedVerificationFor(record);
    _attestationVerifications = {
      ..._attestationVerifications,
      record.captureId: seededVerification,
    };
    notifyListeners();
    if (record.isAttestationAnchored && !seededVerification.isVerified) {
      unawaited(verifyAttestationOnChain(record));
    }
    onProgress?.call(
      const AttestationSubmissionProgress(
        stage: AttestationSubmissionStage.refreshingHistory,
        state: AttestationSubmissionStageState.completed,
        message: 'Local history updated.',
      ),
    );
    return AttestationActionResult.success(pinnedRecord);
  }

  // ── Trade3 account (design/mobile_integration.md) ─────────────────────────

  /// Whether a Trade3 account is linked to this device.
  bool get isTrade3Paired => _isTrade3Paired;

  /// Whether an EP-01 pairing exchange is in flight.
  bool get isTrade3Pairing => _isTrade3Pairing;

  /// A pairing code received via deep link that has not been consumed yet.
  /// Non-null only between the link arriving and the pairing screen opening
  /// (the router redirects there once onboarding allows it).
  String? get pendingTrade3PairingCode => _pendingTrade3PairingCode;

  /// The user's Trade3 project tree (EP-03), or null when never synced.
  List<Trade3MasterContract>? get trade3Hierarchy => _trade3Hierarchy;

  bool get isSyncingTrade3Hierarchy => _isSyncingTrade3Hierarchy;

  /// Last sync failure message, shown non-fatally next to the hierarchy.
  String? get trade3SyncError => _trade3SyncError;

  DateTime? get trade3HierarchySyncedAt => _trade3HierarchySyncedAt;

  void _startTrade3DeepLinkListening() {
    if (_trade3DeepLinkSubscription != null) {
      return;
    }
    unawaited(
      _trade3DeepLinkService.initialPairingCode().then((code) {
        if (code != null && !_isTrade3Pairing) {
          setPendingTrade3PairingCode(code);
        }
      }),
    );
    _trade3DeepLinkSubscription = _trade3DeepLinkService
        .pairingCodeStream()
        .listen(
          (code) => setPendingTrade3PairingCode(code),
          onError: (Object error) {
            debugPrint('[Trade3] deep link stream error: $error');
          },
        );
    unawaited(
      _trade3DeepLinkService.initialTarget().then((target) {
        if (target != null) {
          setPendingLinkTarget(target);
        }
      }),
    );
    _trade3TargetLinkSubscription = _trade3DeepLinkService
        .targetStream()
        .listen(
          setPendingLinkTarget,
          onError: (Object error) {
            debugPrint('[Trade3] deep link stream error: $error');
          },
        );
  }

  /// A payment schedule link waiting to be applied.
  bool get hasPendingLinkTarget => _pendingLinkTarget != null;

  void setPendingLinkTarget(Trade3LinkTarget target) {
    _pendingLinkTarget = target;
    _linkTargetSynced = false;
    notifyListeners();
  }

  /// Selects the payment schedule from the pending link. Returns null when
  /// there is nothing to report yet; the link then stays pending while the
  /// hierarchy syncs.
  Future<ActionResult?> applyPendingLinkTarget() async {
    final link = _pendingLinkTarget;
    if (link == null) {
      return null;
    }

    ActionResult fail(String message) {
      _pendingLinkTarget = null;
      notifyListeners();
      return ActionResult.failure(message);
    }

    if (isAttestationBlocked) {
      return fail(attestationBlockedReason);
    }
    if (!_isTrade3Paired) {
      return fail('Link your Trade3 account, then open the link again.');
    }
    if (!canSelectTrade3Target) {
      return fail(depositRightsMessage);
    }

    final target = Trade3DeepLinkService.resolveTarget(
      _trade3Hierarchy ?? const [],
      link,
    );
    if (target != null) {
      // Cleared first so it can't be applied twice.
      _pendingLinkTarget = null;
      await selectTrade3Target(target);
      return ActionResult.successWithMessage('Selected ${target.displayLabel}');
    }
    if (_isSyncingTrade3Hierarchy) {
      return null;
    }
    if (!_linkTargetSynced) {
      // The schedule may be newer than the cached hierarchy.
      _linkTargetSynced = true;
      unawaited(syncTrade3Hierarchy());
      return null;
    }
    return fail(
      _trade3SyncError ??
          "That payment schedule isn't available to your account.",
    );
  }

  void setPendingTrade3PairingCode(String code) {
    final normalized = code.trim();
    if (normalized.isEmpty) {
      return;
    }
    _pendingTrade3PairingCode = normalized;
    notifyListeners();
  }

  /// Takes the pending pairing code (if any), clearing it so the router
  /// stops routing to /pair. Called by the pairing screen on open.
  String? consumePendingTrade3PairingCode() {
    final code = _pendingTrade3PairingCode;
    if (code == null) {
      return null;
    }
    _pendingTrade3PairingCode = null;
    notifyListeners();
    return code;
  }

  void discardPendingTrade3PairingCode() {
    if (_pendingTrade3PairingCode != null) {
      _pendingTrade3PairingCode = null;
      notifyListeners();
    }
  }

  /// Links this device from a Trade3 QR/pairing code: pairs with Trade3
  /// (EP-01), then signs in to the GL server with the Trade3 token and a
  /// wallet signature. Used for onboarding and to relink.
  Future<ActionResult> pairWithTrade3({required String code}) async {
    if (_isTrade3Pairing) {
      return const ActionResult.failure('Already linking your account.');
    }
    final normalizedCode = code.trim();
    if (normalizedCode.isEmpty) {
      return const ActionResult.failure(
        'Enter the pairing code from your Trade3 profile.',
      );
    }
    final identity = _identity;
    final config = _photoAttestationConfig;
    if (identity == null) {
      return const ActionResult.failure(
        'Create your secure ID before linking your account.',
      );
    }
    if (config == null || !config.isComplete) {
      return const ActionResult.failure(
        'The app is not set up correctly. Reinstall it and try again.',
      );
    }
    // The domain used to reach the server: the one this build is for.
    final domain =
        _photoAttestationClaim?.domain ??
        AppConstants.otpBackendDomain ??
        (AppConstants.otpBackendDevFallbacksEnabled ? 'localhost' : null);
    if (domain == null) {
      return const ActionResult.failure(
        "This app build isn't connected to an organisation.",
      );
    }

    _isTrade3Pairing = true;
    notifyListeners();
    final hadActiveSession = hasActiveSession;
    var pairedWithTrade3 = false;
    var linked = false;
    // Pairing replaces the stored Trade3 tokens; keep them in case it fails.
    final previousTrade3Tokens = await _trade3TokenStore.read();
    final previousGlSession = await _glSession.store.read();
    var signedInToGl = false;
    try {
      // Unlock before spending the single-use pairing code.
      if (!hadActiveSession) {
        final unlock = await startSession(
          promptTitle: 'Confirm your identity',
          promptSubtitle: 'Verify biometrics to link your account.',
        );
        if (!unlock.isSuccess) {
          return unlock;
        }
      }
      final signingKey = _sessionSigningKey;
      if (signingKey == null) {
        return const ActionResult.failure(
          'Your secure signing key is locked. Try again.',
        );
      }

      // device_id tags the backend session with this install; the wallet
      // address is stable per install and always exists by pairing time.
      final trade3Tokens = await _trade3ApiService.pairWithCode(
        normalizedCode,
        deviceId: identity.walletAddress,
      );
      pairedWithTrade3 = true;

      final wallet = identity.walletAddress.toLowerCase();
      final nonce = await _glSession.requestChallenge(
        domain: domain,
        userWallet: wallet,
      );
      final signature = SuiEd25519Account(signingKey)
          .signPersonalMessage(utf8.encode('auth:$wallet:$nonce'))
          .toVariantBcsBase64();
      final result = await _glSession.exchange(
        domain: domain,
        userWallet: wallet,
        nonce: nonce,
        signature: signature,
        trade3AccessToken: trade3Tokens.accessToken,
      );
      signedInToGl = true;
      await _storeRegistration(domain, identity, config, result);
      linked = true;

      _glLinkState = GlLinkState.linked;
      _isTrade3Paired = true;
      _pendingTrade3PairingCode = null;
      _trade3SyncError = null;
      _reconcileSelectedProject();
      unawaited(syncTrade3Hierarchy());
      unawaited(refreshWalletSuiBalance(force: true));
      unawaited(refreshSponsorStatus());
      // Anything that waited while unlinked.
      if (hadActiveSession) {
        unawaited(retryPendingAttestations());
      } else {
        unawaited(retryPendingTrade3Uploads());
      }
      return const ActionResult.success();
    } on Trade3ApiException catch (error) {
      return ActionResult.failure(error.userMessage);
    } on GlSessionException catch (error) {
      return ActionResult.failure(error.userMessage);
    } on PhotoAttestationException catch (error) {
      return ActionResult.failure(error.userMessage);
    } catch (error) {
      debugPrint('[Trade3] pairWithTrade3 unexpected error: $error');
      return const ActionResult.failure(
        'Something went wrong while linking your Trade3 account. '
        'Please try again.',
      );
    } finally {
      // Half-linked is not a state: drop the Trade3 session again.
      if (pairedWithTrade3 && !linked) {
        if (signedInToGl) {
          // Give up the new GL session and put the link state back, so a
          // failed relink cannot lift a block.
          await _glSession.store.markUnlinked(_glLinkState);
          if (previousGlSession != null) {
            await _glSession.store.save(previousGlSession);
          }
          unawaited(_glSession.flushPendingRevoke(domain: domain));
        }
        await _dropTrade3Session();
        if (previousTrade3Tokens != null) {
          await _trade3TokenStore.save(previousTrade3Tokens);
        }
        _isTrade3Paired = previousTrade3Tokens != null;
      }
      if (!hadActiveSession) {
        await endSession();
      }
      _isTrade3Pairing = false;
      notifyListeners();
    }
  }

  Future<void> _storeRegistration(
    String domain,
    IdentityRecord identity,
    PhotoAttestationContractConfig config,
    GlExchangeResult result,
  ) async {
    final userCapObjectId = await _photoAttestationService
        .resolveUserCapObjectId(
          config: config,
          walletAddress: identity.walletAddress,
          preferredObjectId: result.userCapId,
          claimTxDigest: result.txDigest,
        );
    final claim = PhotoAttestationClaimRecord(
      domain: domain,
      userId: result.userId,
      userCapObjectId: userCapObjectId,
      claimTxDigest: result.txDigest,
      claimedAt: _photoAttestationClaim?.claimedAt ?? DateTime.now().toUtc(),
      userEmail: result.userEmail.toLowerCase(),
    );
    await _dataControllers.employee.saveClaimedEmployee(
      employeeId: result.userId,
      companyDomain: domain,
      tenantName: result.domain,
      walletAddress: identity.walletAddress,
      profile: result.profile,
      walletRestored: _wasWalletImported,
    );
    // Saved last: its presence is what marks registration complete.
    await _dataControllers.config.savePhotoAttestationClaim(claim);
    _photoAttestationClaim = claim;
    await _reloadEmployee();
    _hasCompletedRegistration = true;
    _resetNotice = null;
    _deviceRegistration ??= await _secureStateService.storeDeviceRegistration();
  }

  Future<void> _reloadEmployee() async {
    final row = await _dataControllers.employee.loadPrimaryEmployee();
    _employee = row == null ? null : EmployeeRecord.fromJson(row);
  }

  /// Ends an expired GL session and notices a revoked one. Run on launch and
  /// resume.
  Future<void> checkGlSession() async {
    final domain = _photoAttestationClaim?.domain;
    if (domain == null) {
      return;
    }
    try {
      await _glSession.checkSession(
        domain: domain,
        nowUtc: TimeSyncService().nowUtc(),
      );
    } catch (error) {
      debugPrint('[GL] session check failed: $error');
    }
  }

  /// Local check only (no network), so it works offline and costs a capture
  /// nothing.
  Future<void> _endExpiredSession() async {
    try {
      await _glSession.endIfExpired(TimeSyncService().nowUtc());
    } catch (error) {
      debugPrint('[GL] expiry check failed: $error');
    }
  }

  /// Reads company, role and deposit permission again, so changes made in
  /// Trade3 are picked up. Best effort: the last known values stay.
  Future<void> refreshTrade3Profile() async {
    try {
      final profile = await _trade3ApiService.fetchProfile();
      // Ignore a profile that isn't for the account stored here.
      final stored = _employee?.trade3UserId ?? '';
      if (stored.isNotEmpty && stored != profile.userId) {
        return;
      }
      if (await _dataControllers.employee.updateTrade3Profile(profile)) {
        await _reloadEmployee();
      }
      await _applyDepositPermission(profile.canDepositDocuments);
      notifyListeners();
    } on Trade3UnauthenticatedException {
      await _handleTrade3Unauthenticated();
    } catch (error) {
      debugPrint('[Trade3] profile refresh failed: $error');
    }
  }

  Future<void> _applyDepositPermission(bool? canDeposit) async {
    if (canDeposit == null) {
      return;
    }
    _trade3CanDeposit = canDeposit;
    await _dataControllers.config.saveTrade3CanDeposit(canDeposit);
    if (!canDeposit) {
      await selectTrade3Target(null);
      return;
    }
    // The right was granted (back): retry uploads it had refused.
    final refused = _attestationHistory
        .where(
          (record) =>
              record.trade3UploadStatus?.toUpperCase() == 'FAILED' &&
              record.trade3ErrorMessage == depositRightsMessage,
        )
        .toList();
    for (final record in refused) {
      await _updateAttestationRecord(
        record,
        trade3UploadStatus: 'PENDING',
        trade3ErrorMessage: '',
      );
    }
    if (refused.isNotEmpty) {
      unawaited(retryPendingTrade3Uploads());
    }
  }

  /// EP-03: refreshes the Trade3 project tree. Silent failures keep the last
  /// synced hierarchy; an expired session drops the pairing state so the
  /// user is routed to pairing again.
  Future<void> syncTrade3Hierarchy() async {
    if (_isSyncingTrade3Hierarchy || !_isTrade3Paired) {
      return;
    }
    _isSyncingTrade3Hierarchy = true;
    _trade3SyncError = null;
    notifyListeners();
    unawaited(refreshTrade3Profile());
    try {
      _trade3Hierarchy = await _trade3ApiService.syncHierarchy();
      _trade3HierarchySyncedAt = DateTime.now().toUtc();
      await _persistTrade3Hierarchy();
      await _dropTrade3TargetIfMissing();
    } on Trade3UnauthenticatedException {
      await _handleTrade3Unauthenticated();
    } on Trade3ApiException catch (error) {
      _trade3SyncError = error.userMessage;
    } catch (error) {
      debugPrint('[Trade3] syncTrade3Hierarchy unexpected error: $error');
      _trade3SyncError =
          "Couldn't load your Trade3 projects. Try again in a moment.";
    } finally {
      _isSyncingTrade3Hierarchy = false;
      notifyListeners();
    }
    if (_trade3ResyncRequested) {
      _trade3ResyncRequested = false;
      await syncTrade3Hierarchy();
    }
  }

  /// Like [syncTrade3Hierarchy], but if a sync is already running it queues
  /// another one, since the running one may predate the latest upload.
  Future<void> _resyncTrade3Hierarchy() async {
    if (_isSyncingTrade3Hierarchy) {
      _trade3ResyncRequested = true;
      return;
    }
    await syncTrade3Hierarchy();
  }

  /// Runs the Trade3 pin as a visible submission step and returns the record
  /// with its upload outcome. A slow upload keeps going in the background.
  Future<AttestationRecord> _uploadToTrade3WithProgress(
    AttestationRecord record,
    void Function(AttestationSubmissionProgress progress)? onProgress,
  ) async {
    // Nothing to pin yet: queued or failed on-chain rows are uploaded by the
    // existing sweep once they anchor.
    if (!record.hasTrade3Target || !record.isAttestationAnchored) {
      return record;
    }
    void report(AttestationSubmissionStageState state, String message) {
      onProgress?.call(
        AttestationSubmissionProgress(
          stage: AttestationSubmissionStage.uploadingToTrade3,
          state: state,
          message: message,
        ),
      );
    }

    // The chain step already started this upload and it may even have
    // finished, so always work from the stored record: passing the stale one
    // would pin the same file twice.
    AttestationRecord stored() => _attestationHistory.firstWhere(
      (item) => item.captureId == record.captureId,
      orElse: () => record,
    );
    report(AttestationSubmissionStageState.active, 'Sending to Trade3.');
    try {
      await uploadRecordToTrade3(stored()).timeout(const Duration(seconds: 45));
    } on TimeoutException {
      report(
        AttestationSubmissionStageState.pending,
        'Still sending to Trade3 - it will finish in the background.',
      );
    } catch (error) {
      // The Sui anchor already succeeded; never fail the submission here.
      debugPrint('[Trade3] upload step failed: $error');
    }
    final latest = stored();
    if (latest.trade3UploadStatus?.toUpperCase() == 'UPLOADED') {
      report(AttestationSubmissionStageState.completed, 'Sent to Trade3.');
    } else if ((latest.trade3ErrorMessage ?? '').isNotEmpty) {
      report(
        AttestationSubmissionStageState.failed,
        latest.trade3ErrorMessage!,
      );
    }
    return latest;
  }

  /// The Trade3 hierarchy target new captures are pinned to (EP-04), or null
  /// when captures go to Trade3 with no target.
  Trade3TargetSelection? get selectedTrade3Target => _selectedTrade3Target;

  /// Chooses the payment schedule new captures go to. While paired this also
  /// makes the derived `t3:` project the active one: it is upserted into the
  /// local projects table (captures reference it by foreign key) and
  /// persisted so the choice survives restarts. Passing null clears it.
  Future<void> selectTrade3Target(Trade3TargetSelection? target) async {
    if (target != null && !canSelectTrade3Target) {
      return;
    }
    _selectedTrade3Target = target;
    if (target != null) {
      final existing = _projects.where((p) => p.projectId == target.projectId);
      final project = ProjectRecord(
        projectId: target.projectId,
        title: target.projectTitle,
        createdAt: existing.isEmpty
            ? DateTime.now().toUtc()
            : existing.first.createdAt,
      );
      await _dataControllers.project.saveProject(project.toJson());
      _projects = [
        ..._projects.where((p) => p.projectId != project.projectId),
        project,
      ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      _selectedProjectId = project.projectId;
    } else if (Trade3TargetSelection.isTrade3ProjectId(_selectedProjectId)) {
      _selectedProjectId = null;
    }
    await _persistSelectedProject();
    await _dataControllers.config.saveTrade3Target(
      target == null ? null : jsonEncode(target.toJson()),
    );
    notifyListeners();
  }

  Future<void> _persistTrade3Hierarchy() async {
    final hierarchy = _trade3Hierarchy;
    await _dataControllers.config.saveTrade3HierarchyCache(
      hierarchy == null
          ? null
          : jsonEncode({
              'syncedAt': _trade3HierarchySyncedAt?.toIso8601String(),
              'master_contracts': [for (final c in hierarchy) c.toJson()],
            }),
    );
  }

  Future<void> _restoreTrade3Cache() async {
    try {
      final rawHierarchy = await _dataControllers.config
          .loadTrade3HierarchyCache();
      if (rawHierarchy != null) {
        final decoded = jsonDecode(rawHierarchy) as Map<String, dynamic>;
        _trade3Hierarchy = Trade3MasterContract.listFromJson(
          decoded['master_contracts'],
        );
        final syncedAt = decoded['syncedAt'] as String?;
        _trade3HierarchySyncedAt = syncedAt == null
            ? null
            : DateTime.tryParse(syncedAt);
      }
      final rawTarget = await _dataControllers.config.loadTrade3Target();
      if (rawTarget != null) {
        final target = Trade3TargetSelection.fromJson(
          jsonDecode(rawTarget) as Map<String, dynamic>,
        );
        _selectedTrade3Target = target;
        _selectedProjectId = target.projectId;
      }
    } catch (error) {
      // A corrupt cache must never block startup; the next sync rebuilds it.
      debugPrint('[Trade3] restoring cached hierarchy failed: $error');
    }
  }

  /// After a successful sync, forgets a stored target whose payment schedule
  /// no longer exists in the user's tree (status is deliberately not
  /// considered - completed schedules stay selectable).
  Future<void> _dropTrade3TargetIfMissing() async {
    final target = _selectedTrade3Target;
    final hierarchy = _trade3Hierarchy;
    if (target == null || hierarchy == null) {
      return;
    }
    final stillExists = hierarchy.any(
      (contract) =>
          contract.id == target.masterContractId &&
          contract.transactions.any(
            (transaction) =>
                transaction.id == target.transactionId &&
                transaction.paymentSchedules.any(
                  (schedule) => schedule.id == target.paymentScheduleId,
                ),
          ),
    );
    if (!stillExists) {
      await selectTrade3Target(null);
    }
  }

  /// Keeps the active project consistent with the pairing mode: paired
  /// users only ever have a Trade3-derived project, unpaired users only a
  /// local one. Falls back to the newest local project after unpairing.
  void _reconcileSelectedProject() {
    final selected = _selectedProjectId;
    final isTrade3Project = Trade3TargetSelection.isTrade3ProjectId(selected);
    if (_isTrade3Paired) {
      if (!isTrade3Project) {
        _selectedProjectId = _selectedTrade3Target?.projectId;
      }
      return;
    }
    if (isTrade3Project || selected == null) {
      final locals = localProjects;
      _selectedProjectId = locals.isEmpty ? null : locals.first.projectId;
      unawaited(_persistSelectedProject());
    }
  }

  /// EP-04: pins an anchored record's file to its chosen Trade3 payment
  /// schedule. Fire-and-forget from the Sui success path - the capture flow
  /// must not block on Trade3 - with [retryPendingTrade3Uploads] sweeping up
  /// rows that stayed PENDING (network drop, expired session at the time,
  /// offline capture whose Sui anchor only landed later).
  Future<void> uploadRecordToTrade3(AttestationRecord record) {
    final inFlight = _trade3UploadsInFlight[record.captureId];
    if (inFlight != null) {
      return inFlight;
    }
    final upload = _performTrade3Upload(record).whenComplete(() {
      _trade3UploadsInFlight.remove(record.captureId);
    });
    _trade3UploadsInFlight[record.captureId] = upload;
    return upload;
  }

  Future<void> _performTrade3Upload(AttestationRecord record) async {
    if (!record.hasTrade3Target ||
        !record.isAttestationAnchored ||
        record.trade3UploadStatus?.toUpperCase() == 'UPLOADED') {
      return;
    }
    try {
      // The local file is the exact bytes that were hashed and attested -
      // for photos that includes the GPS-EXIF strip, so Trade3's server-side
      // hash matches the on-chain one.
      final file = File(record.localAssetPath);
      if (!await file.exists()) {
        await _updateAttestationRecord(
          record,
          trade3UploadStatus: 'FAILED',
          trade3ErrorMessage:
              'The captured file is no longer on this device, so it could '
              'not be uploaded to Trade3.',
        );
        notifyListeners();
        return;
      }
      final bytes = await file.readAsBytes();
      final pinned = await _trade3ApiService.uploadDocuments(
        transactionId: record.trade3TransactionId!,
        paymentScheduleId: record.trade3PaymentScheduleId!,
        files: [Trade3UploadFile(filename: record.assetName, bytes: bytes)],
      );
      // One file went up, so exactly one record came back (verified by the
      // service). The server's hash must be the hash of the file we anchored
      // on Sui - otherwise "uploaded" would not mean "the same bytes".
      final pinnedDocument = pinned.single;
      if (!Trade3ApiService.hashesMatch(
        pinnedDocument.documentHash,
        record.contentSha256,
      )) {
        await _updateAttestationRecord(
          record,
          trade3UploadStatus: 'FAILED',
          trade3ErrorMessage:
              'Trade3 stored this file under a different hash than the one '
              'recorded on-chain, so the upload was not accepted as verified.',
          trade3DocumentId: pinnedDocument.id,
        );
        notifyListeners();
        return;
      }
      await _updateAttestationRecord(
        record,
        trade3UploadStatus: 'UPLOADED',
        trade3ErrorMessage: '',
        trade3DocumentId: pinnedDocument.id,
        trade3IpfsCid: pinnedDocument.ipfsCid,
      );
      notifyListeners();
      // So the new document shows up under its payment schedule.
      unawaited(_resyncTrade3Hierarchy());
    } on Trade3UnauthenticatedException catch (error) {
      // Session dead - keep the row PENDING; the sweep retries once the
      // user re-pairs.
      await _updateAttestationRecord(
        record,
        trade3UploadStatus: 'PENDING',
        trade3ErrorMessage: error.userMessage,
      );
      await _handleTrade3Unauthenticated();
      notifyListeners();
    } on Trade3UploadVerificationException catch (error) {
      // Accepted by the server but not confirmed - it may already hold the
      // file, so retrying blindly could duplicate it.
      await _updateAttestationRecord(
        record,
        trade3UploadStatus: 'FAILED',
        trade3ErrorMessage: error.userMessage,
      );
      notifyListeners();
    } on Trade3ApiException catch (error) {
      // Trade3 refuses /pin without the deposit right. Ask again, since it
      // may have been removed after the capture.
      if (error.statusCode != null) {
        await refreshTrade3Profile();
        if (!canSelectTrade3Target) {
          await _updateAttestationRecord(
            record,
            trade3UploadStatus: 'FAILED',
            trade3ErrorMessage: depositRightsMessage,
          );
          notifyListeners();
          return;
        }
      }
      // Definitive rejections (400/403/404) can never succeed on retry;
      // network-level and server-side (5xx) failures stay retryable.
      final statusCode = error.statusCode;
      final isDefinitive =
          statusCode != null && statusCode >= 400 && statusCode < 500;
      await _updateAttestationRecord(
        record,
        trade3UploadStatus: isDefinitive ? 'FAILED' : 'PENDING',
        trade3ErrorMessage: error.userMessage,
      );
      notifyListeners();
    } catch (error) {
      debugPrint('[Trade3] uploadRecordToTrade3 unexpected error: $error');
      await _updateAttestationRecord(
        record,
        trade3UploadStatus: 'PENDING',
        trade3ErrorMessage:
            'The upload to Trade3 could not be completed. It will retry '
            'automatically.',
      );
      notifyListeners();
    }
  }

  /// Retries every anchored record still waiting on its Trade3 pin. Runs on
  /// the same triggers as the Sui queue sweep (resume, connectivity return)
  /// but, unlike it, needs no biometric unlock - the upload uses the paired
  /// Trade3 tokens, never the Sui signing key.
  Future<void> retryPendingTrade3Uploads() async {
    if (!_isTrade3Paired) {
      return;
    }
    final pending = _attestationHistory
        .where(
          (record) =>
              record.hasTrade3Target &&
              record.isAttestationAnchored &&
              record.isTrade3UploadPending &&
              !_trade3UploadsInFlight.containsKey(record.captureId),
        )
        .toList();
    for (final record in pending) {
      // Sequential: each upload is a whole file, and bursts would compete
      // with any in-flight Sui resubmission for bandwidth.
      await uploadRecordToTrade3(record);
    }
  }

  /// A dead Trade3 session ends the GL one too. An install that never linked
  /// to GL (registered by OTP) just goes back to unpaired, as before.
  Future<void> _handleTrade3Unauthenticated() async {
    if (_glLinkState == GlLinkState.linked) {
      await _endTrade3Link(GlLinkState.expired);
      _trade3SyncError = attestationBlockedReason;
      notifyListeners();
      return;
    }
    _isTrade3Paired = false;
    _trade3Hierarchy = null;
    _trade3HierarchySyncedAt = null;
    _selectedTrade3Target = null;
    _trade3SyncError =
        'Your Trade3 session has ended. Pair your account again.';
    _reconcileSelectedProject();
    unawaited(_persistTrade3Hierarchy());
    unawaited(_dataControllers.config.saveTrade3Target(null));
  }

  /// Rebuilds history for this wallet from its on-chain attestations and the
  /// documents Trade3 pinned through Granite. Files themselves are not
  /// restored: Trade3 offers no download.
  Future<ActionResult> restoreFiles() async {
    if (_isRestoringFiles) {
      return const ActionResult.failure('Already restoring.');
    }
    final identity = _identity;
    final config = _photoAttestationConfig;
    if (identity == null || config == null || !_hasCompletedRegistration) {
      return const ActionResult.failure('Link your account first.');
    }
    if (isAttestationBlocked || !_isTrade3Paired) {
      return const ActionResult.failure(relinkMessage);
    }

    _isRestoringFiles = true;
    try {
      final contracts = await _trade3ApiService.syncHierarchy();
      final events = await _photoAttestationService.listAttestationEvents(
        config: config,
        walletAddress: identity.walletAddress,
      );
      final plan = buildRestorePlan(
        contracts: contracts,
        events: events,
        walletAddresses: {identity.walletAddress},
        publicKeyHex: identity.publicKeyHex,
        existingHashes: {
          for (final record in _attestationHistory) record.contentSha256,
        },
        now: DateTime.now().toUtc(),
      );
      await _saveRestored(plan);
      // Success counts even with nothing to restore.
      await _dataControllers.employee.markFilesRestored();
      await _reloadEmployee();
      return ActionResult.successWithMessage(_restoreSummary(plan));
    } on Trade3UnauthenticatedException {
      await _handleTrade3Unauthenticated();
      return const ActionResult.failure(relinkMessage);
    } on Trade3ApiException catch (error) {
      return ActionResult.failure(error.userMessage);
    } catch (error) {
      debugPrint('[Restore] failed: $error');
      return const ActionResult.failure(
        "Couldn't restore your files. Check your connection and try again.",
      );
    } finally {
      _isRestoringFiles = false;
      notifyListeners();
    }
  }

  /// Same method as [restoreFiles], for the wallets of the account's other
  /// devices. Can be run again whenever they have added more.
  Future<ActionResult> restoreOtherDeviceFiles() async {
    if (_isRestoringFiles) {
      return const ActionResult.failure('Already restoring.');
    }
    final identity = _identity;
    final config = _photoAttestationConfig;
    final claim = _photoAttestationClaim;
    if (identity == null ||
        config == null ||
        claim == null ||
        !_hasCompletedRegistration) {
      return const ActionResult.failure('Link your account first.');
    }
    if (isAttestationBlocked || !_isTrade3Paired) {
      return const ActionResult.failure(relinkMessage);
    }

    _isRestoringFiles = true;
    try {
      final own = identity.walletAddress.toLowerCase();
      final others = {
        for (final wallet in await _glSession.listWallets(domain: claim.domain))
          if (wallet.toLowerCase() != own) wallet,
      };
      if (others.isEmpty) {
        return const ActionResult.successWithMessage(
          'No other devices on this account.',
        );
      }
      final contracts = await _trade3ApiService.syncHierarchy();
      final events = <AttestationEvent>[
        for (final wallet in others)
          ...await _photoAttestationService.listAttestationEvents(
            config: config,
            walletAddress: wallet,
          ),
      ];
      final plan = buildRestorePlan(
        contracts: contracts,
        events: events,
        walletAddresses: others,
        publicKeyHex: '',
        existingHashes: {
          for (final record in _attestationHistory) record.contentSha256,
        },
        now: DateTime.now().toUtc(),
      );
      await _saveRestored(plan);
      final restored = plan.records.length;
      return ActionResult.successWithMessage(
        restored == 0
            ? 'Nothing new to restore.'
            : 'Restored $restored ${restored == 1 ? 'record' : 'records'}. '
                  'The files themselves cannot be downloaded yet.',
      );
    } on Trade3UnauthenticatedException {
      await _handleTrade3Unauthenticated();
      return const ActionResult.failure(relinkMessage);
    } on Trade3ApiException catch (error) {
      return ActionResult.failure(error.userMessage);
    } on GlSessionException catch (error) {
      return ActionResult.failure(error.userMessage);
    } catch (error) {
      debugPrint('[Restore] other devices failed: $error');
      return const ActionResult.failure(
        "Couldn't restore your files. Check your connection and try again.",
      );
    } finally {
      _isRestoringFiles = false;
      notifyListeners();
    }
  }

  Future<void> _saveRestored(RestorePlan plan) async {
    // Projects first: history rows reference them.
    for (final project in plan.projects) {
      if (_projects.any((item) => item.projectId == project.projectId)) {
        continue;
      }
      await _dataControllers.project.saveProject(project.toJson());
      _projects = [..._projects, project]
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    }
    for (final record in plan.records) {
      if (record.isFile) {
        final file = UploadedFileRecord.fromAttestationRecord(record);
        await _dataControllers.uploadedFile.saveUploadedFile(file.toJson());
        _uploadedFileHistory = [..._uploadedFileHistory, file]
          ..sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
      } else {
        final photo = PhotoCaptureRecord.fromAttestationRecord(record);
        await _dataControllers.photoCapture.savePhotoCapture(photo.toJson());
        _photoCaptureHistory = [..._photoCaptureHistory, photo]
          ..sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
      }
    }
    _syncAttestationHistory();
    _attestationVerifications = {
      ..._attestationVerifications,
      for (final record in plan.records)
        record.captureId: _seedVerificationFor(record),
    };
    notifyListeners();
    // One at a time, in the background: there can be many.
    unawaited(() async {
      for (final record in plan.records) {
        await verifyAttestationOnChain(record);
      }
    }());
  }

  String _restoreSummary(RestorePlan plan) {
    final restored = plan.records.length;
    return [
      restored == 0
          ? 'Nothing new to restore.'
          : 'Restored $restored ${restored == 1 ? 'record' : 'records'}.',
      if (plan.alreadyOnDevice > 0)
        '${plan.alreadyOnDevice} already on this phone.',
      if (plan.notAttestedByThisWallet > 0)
        '${plan.notAttestedByThisWallet} Trade3 files have no record for this '
            'secure ID.',
      if (restored > 0) 'The files themselves cannot be downloaded yet.',
    ].join(' ');
  }

  /// Unlinks Trade3 and the GL server. Takes effect on this device at once,
  /// even offline; attestation stays blocked until the next QR scan.
  Future<ActionResult> disconnectTrade3() async {
    await _endTrade3Link(GlLinkState.unlinkedByUser);
    return const ActionResult.success();
  }

  Future<void> _endTrade3Link(GlLinkState reason) async {
    // Already blocked: keep the first reason.
    if (!isAttestationBlocked) {
      _glLinkState = reason;
      await _glSession.store.markUnlinked(reason);
    }
    _clearTrade3State();
    _lockQueue(reason: 'trade3_unlinked');
    await _dropTrade3Session();
    final domain = _photoAttestationClaim?.domain;
    if (domain != null) {
      unawaited(_glSession.flushPendingRevoke(domain: domain));
    }
    notifyListeners();
  }

  /// EP-05 where possible, then forget the tokens regardless.
  Future<void> _dropTrade3Session() async {
    try {
      await _trade3ApiService.disconnect().timeout(const Duration(seconds: 10));
    } catch (error) {
      debugPrint('[Trade3] logout failed: ${error.runtimeType}');
    }
    await _trade3TokenStore.clear();
  }

  void _clearTrade3State() {
    _isTrade3Paired = false;
    _trade3Hierarchy = null;
    _trade3HierarchySyncedAt = null;
    _trade3SyncError = null;
    _pendingTrade3PairingCode = null;
    _pendingLinkTarget = null;
    _selectedTrade3Target = null;
    _trade3CanDeposit = null;
    _reconcileSelectedProject();
    unawaited(_persistTrade3Hierarchy());
    unawaited(_dataControllers.config.saveTrade3Target(null));
    unawaited(_dataControllers.config.saveTrade3CanDeposit(null));
    notifyListeners();
  }

  @override
  void dispose() {
    if (identical(_current, this)) {
      _current = null;
    }
    _sessionTicker?.cancel();
    _queueUnlockTicker?.cancel();
    unawaited(_trade3DeepLinkSubscription?.cancel());
    unawaited(_trade3TargetLinkSubscription?.cancel());
    unawaited(_dataControllers.dispose());
    super.dispose();
  }

  Future<void> _persistSelectedProject() async {
    await _dataControllers.config.saveSelectedProjectId(_selectedProjectId);
  }

  Future<void> _loadDatabaseState() async {
    final employeeRow = await _dataControllers.employee.loadPrimaryEmployee();
    final projectRows = await _dataControllers.project.loadProjects();
    final photoCaptureRows = await _dataControllers.photoCapture
        .loadPhotoCaptures();
    final uploadedFileRows = await _dataControllers.uploadedFile
        .loadUploadedFiles();
    final selectedProjectId = await _dataControllers.config
        .loadSelectedProjectId();
    _photoAttestationConfig = await _dataControllers.config
        .syncPhotoAttestationContractConfig();
    _photoAttestationClaim = await _dataControllers.config
        .loadPhotoAttestationClaim();
    _offlineCaptureForced = await _dataControllers.config
        .loadOfflineCaptureForced();
    _gpsCaptureForcedNull = await _dataControllers.config
        .loadGpsCaptureForcedNull();

    _employee = employeeRow == null
        ? null
        : EmployeeRecord.fromJson(employeeRow);

    // Sync wallet address for existing employees if identity exists but employee doesn't have wallet
    if (_employee != null &&
        _identity != null &&
        _employee!.walletAddress.isEmpty) {
      await _dataControllers.employee.updateWalletAddress(
        _identity!.walletAddress,
      );
      final updatedRow = await _dataControllers.employee.loadPrimaryEmployee();
      _employee = updatedRow == null
          ? null
          : EmployeeRecord.fromJson(updatedRow);
    }
    _projects = projectRows.map(ProjectRecord.fromJson).toList(growable: false)
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    _photoCaptureHistory =
        photoCaptureRows
            .map(PhotoCaptureRecord.fromJson)
            .toList(growable: false)
          ..sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
    _uploadedFileHistory =
        uploadedFileRows
            .map(UploadedFileRecord.fromJson)
            .toList(growable: false)
          ..sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
    _lastPhotoCapture = _photoCaptureHistory.isEmpty
        ? null
        : _photoCaptureHistory.first;
    _lastUploadedFile = _uploadedFileHistory.isEmpty
        ? null
        : _uploadedFileHistory.first;
    _syncAttestationHistory();
    _lastAttestation = ownAttestationHistory.firstOrNull;
    _attestationVerifications = {
      for (final attestation in _attestationHistory)
        attestation.captureId: _localVerification(attestation),
    };
    _verificationRetryCounts = const {};

    final hasSavedSelection =
        selectedProjectId != null &&
        _projects.any((project) => project.projectId == selectedProjectId);
    _selectedProjectId = hasSavedSelection
        ? selectedProjectId
        : _projects.isEmpty
        ? null
        : _projects.first.projectId;
    _hasCompletedRegistration = _photoAttestationClaim != null;
    _requiresLocalDataInitialization = _employee == null;

    if (!hasSavedSelection || _selectedProjectId == null) {
      await _persistSelectedProject();
    }
  }

  Future<AttestationRecord> _submitPhotoAttestation(
    AttestationRecord record, {
    required SuiED25519PrivateKey sessionSigningKey,
    String? gpsLabel,
    String? altitudeLabel,
    String? projectId,
    // Offline-queue at-rest encryption (§7.3): non-null exactly when
    // `record` came off the queue with its plaintext columns blanked -
    // reads below prefer this over `record` for the fields §7.3 encrypts.
    // `_updateAttestationRecord` also receives it, so a row that actually
    // anchors on this attempt gets declassified (plaintext restored,
    // ciphertext dropped) rather than staying blank forever.
    AttestationRecord? decryptedRecord,
  }) async {
    final submissionSource = decryptedRecord ?? record;
    final identity = _identity;
    final config = _photoAttestationConfig;
    final claim = _photoAttestationClaim;
    if (identity == null ||
        config == null ||
        claim == null ||
        !config.isComplete) {
      return _updateAttestationRecord(
        record,
        suiSubmissionStatus: 'FAILED_NOT_CONFIGURED',
        suiErrorMessage:
            'Verification is not configured for this app, so the record could not be submitted.',
        decryptedRecord: decryptedRecord,
      );
    }

    try {
      final args = PhotoAttestationTxArgs(
        imageSha256: submissionSource.imageSha256,
        gps: resolveAttestationLabel(
          gpsLabel,
          fallback: AppConstants.attestationUnknownLabel,
        ),
        altitude: resolveAttestationLabel(
          altitudeLabel,
          fallback: AppConstants.attestationUnknownLabel,
        ),
        projectId: resolveAttestationLabel(
          projectId,
          fallback: AppConstants.attestationUnassignedLabel,
        ),
        capturedAtMs: record.capturedAt.millisecondsSinceEpoch,
        isOnline: submissionSource.isOnline,
        isForcedOffline: submissionSource.isForcedOffline,
        internetNullReasonHashHex: submissionSource.internetNullReasonHash,
        hasGps: submissionSource.hasGps,
        isGpsForcedNull: submissionSource.isGpsForcedNull,
        gpsNullReasonHashHex: submissionSource.gpsNullReasonHash,
      );
      final submission = await _attestWithSponsorship(
        sponsored: (sponsorStatus) =>
            _photoAttestationService.attestPhotoSponsored(
              identity: identity,
              signingKey: sessionSigningKey,
              config: config,
              claim: claim,
              sponsorStatus: sponsorStatus,
              args: args,
            ),
        selfPaid: () => _photoAttestationService.attestPhoto(
          identity: identity,
          signingKey: sessionSigningKey,
          config: config,
          claim: claim,
          imageSha256: args.imageSha256,
          gps: args.gps,
          altitude: args.altitude,
          projectId: args.projectId,
          capturedAtMs: args.capturedAtMs,
          isOnline: args.isOnline,
          isForcedOffline: args.isForcedOffline,
          internetNullReasonHashHex: args.internetNullReasonHashHex,
          hasGps: args.hasGps,
          isGpsForcedNull: args.isGpsForcedNull,
          gpsNullReasonHashHex: args.gpsNullReasonHashHex,
        ),
      );
      final updated = await _updateAttestationRecord(
        record,
        suiTxDigest: submission.transactionDigest,
        suiObjectId: claim.userCapObjectId,
        suiSubmissionStatus: submission.status,
        suiErrorMessage: '',
        incrementAttempt: true,
        decryptedRecord: decryptedRecord,
      );
      // EP-04: once the Sui anchor is confirmed, pin the same file to the
      // record's Trade3 target. Fire-and-forget - never blocks the capture
      // flow; failures fall to the pending sweep.
      if (updated.hasTrade3Target && updated.isAttestationAnchored) {
        unawaited(uploadRecordToTrade3(updated));
      }
      final verification = submission.verification;
      if (verification != null) {
        _attestationVerifications = {
          ..._attestationVerifications,
          record.captureId: AttestationChainVerificationRecord(
            state: verification.isVerified
                ? AttestationChainVerificationState.verified
                : AttestationChainVerificationState.mismatched,
            checkedAt: DateTime.now().toUtc(),
            transactionDigest: verification.transactionDigest,
            transactionStatus: verification.transactionStatus,
            photoHashMatches: verification.photoHashMatches,
            senderMatches: verification.senderMatches,
            gpsMatches: verification.gpsMatches,
            altitudeMatches: verification.altitudeMatches,
            projectIdMatches: verification.projectIdMatches,
            timestampWithinTolerance: verification.timestampWithinTolerance,
            chainTimestamp: verification.chainTimestamp,
            failureReason: verification.failureReason,
          ),
        };
      }
      return updated;
    } on SponsorAttestationException catch (error) {
      debugPrint(
        '[SPONSOR][${record.captureId}] ${error.code}: '
        '${error.rawMessage ?? error.userMessage}',
      );
      return _updateAttestationRecord(
        record,
        suiObjectId: claim.userCapObjectId,
        suiSubmissionStatus: error.keepQueued
            ? 'PENDING_SUBMISSION'
            : 'FAILED_SUBMISSION',
        suiErrorMessage: error.userMessage,
        incrementAttempt: true,
        decryptedRecord: decryptedRecord,
      );
    } on PhotoAttestationException catch (error) {
      return _updateAttestationRecord(
        record,
        suiObjectId: claim.userCapObjectId,
        suiSubmissionStatus: _isNetworkClassFailure(error)
            ? 'PENDING_SUBMISSION'
            : 'FAILED_SUBMISSION',
        suiErrorMessage: error.userMessage,
        incrementAttempt: true,
        decryptedRecord: decryptedRecord,
      );
    } catch (error) {
      return _updateAttestationRecord(
        record,
        suiObjectId: claim.userCapObjectId,
        suiSubmissionStatus: _isNetworkClassFailure(error)
            ? 'PENDING_SUBMISSION'
            : 'FAILED_SUBMISSION',
        suiErrorMessage: 'The verification submission failed: $error',
        incrementAttempt: true,
        decryptedRecord: decryptedRecord,
      );
    }
  }

  /// Routes a submission through the domain's sponsor when sponsorship is
  /// on. Falls back to the wallet paying its own fee only when the sponsor
  /// reports itself off or unavailable (503) *and* the wallet passes the
  /// usual balance gate; quota (409) and rate-limit (429) responses never
  /// fall back, so a capped user doesn't silently start spending their own
  /// funds - those, like an unavailable sponsor with no balance to fall back
  /// on, keep the capture queued.
  Future<T> _attestWithSponsorship<T>({
    required Future<T> Function(SponsorStatus sponsorStatus) sponsored,
    required Future<T> Function() selfPaid,
  }) async {
    final sponsorStatus = _sponsorStatus;
    if (!sponsorStatus.enabled) {
      return selfPaid();
    }
    try {
      return await sponsored(sponsorStatus);
    } on SponsorAttestationException catch (error) {
      if (!error.allowsSelfPayFallback) {
        rethrow;
      }
      await refreshWalletSuiBalance(force: true);
      if (!hasEnoughSuiForAttestation) {
        rethrow;
      }
      debugPrint('[SPONSOR] ${error.code}; falling back to self-paid gas');
      return selfPaid();
    }
  }

  // Treats a Sui object-version race (a stale gas-coin reference from
  // submitting several queued attestations back-to-back - see
  // photo_attestation_service.dart's own 3-attempt retry for this) the same
  // as a network failure here too: not a real rejection, so it must stay
  // PENDING_SUBMISSION rather than terminate as FAILED_SUBMISSION. That
  // keeps it in the same queue as every other pending row, picked up by the
  // existing periodic sweep infrastructure (connectivity-restored trigger,
  // app-foreground trigger, and app.dart's 20s fallback poll) - an
  // unbounded, properly-paced retry until it succeeds, rather than a
  // second bespoke queue duplicating that same machinery.
  bool _isNetworkClassFailure(Object error) {
    if (isTransientNetworkError(error)) {
      return true;
    }
    if (error is PhotoAttestationException) {
      return looksLikeTransientNetworkFailure(error.rawMessage) ||
          looksLikeTransientNetworkFailure(error.userMessage) ||
          looksLikeObjectVersionRaceFailure(error.rawMessage) ||
          looksLikeObjectVersionRaceFailure(error.userMessage);
    }
    return looksLikeTransientNetworkFailure('$error') ||
        looksLikeObjectVersionRaceFailure('$error');
  }

  /// A `FAILED_SUBMISSION` row whose recorded error was actually a
  /// network/object-version-race failure - i.e. one that predates this
  /// classification living in [_isNetworkClassFailure] (or that otherwise
  /// slipped through), so it's stuck permanently excluded from the normal
  /// PENDING_SUBMISSION sweep for no good reason. The retry sweep also
  /// picks these up, so a row doesn't stay stranded just because it failed
  /// once before this classification existed.
  bool _isRecoverableFailure(AttestationRecord record) {
    if (!record.isAttestationFailed) {
      return false;
    }
    final message = record.suiErrorMessage;
    return looksLikeTransientNetworkFailure(message) ||
        looksLikeObjectVersionRaceFailure(message);
  }

  Future<AttestationRecord> _submitFileAttestation(
    AttestationRecord record, {
    required SuiED25519PrivateKey sessionSigningKey,
    required String? projectId,
    // Offline-queue at-rest encryption (§7.3) - see
    // _submitPhotoAttestation's parameter doc.
    AttestationRecord? decryptedRecord,
  }) async {
    final submissionSource = decryptedRecord ?? record;
    final identity = _identity;
    final config = _photoAttestationConfig;
    final claim = _photoAttestationClaim;
    if (identity == null ||
        config == null ||
        claim == null ||
        !config.isComplete) {
      return _updateAttestationRecord(
        record,
        suiSubmissionStatus: 'FAILED_NOT_CONFIGURED',
        suiErrorMessage:
            'Verification is not configured for this app, so the record could not be submitted.',
        decryptedRecord: decryptedRecord,
      );
    }

    try {
      final args = FileAttestationTxArgs(
        contentSha256: submissionSource.contentSha256,
        fileId: submissionSource.fileId,
        projectId: resolveAttestationLabel(
          projectId,
          fallback: AppConstants.attestationUnassignedLabel,
        ),
        capturedAtMs: record.capturedAt.millisecondsSinceEpoch,
        isOnline: submissionSource.isOnline,
        isForcedOffline: submissionSource.isForcedOffline,
        internetNullReasonHashHex: submissionSource.internetNullReasonHash,
      );
      final submission = await _attestWithSponsorship(
        sponsored: (sponsorStatus) =>
            _photoAttestationService.attestFileSponsored(
              identity: identity,
              signingKey: sessionSigningKey,
              config: config,
              claim: claim,
              sponsorStatus: sponsorStatus,
              record: submissionSource,
              args: args,
            ),
        selfPaid: () => _photoAttestationService.attestFile(
          identity: identity,
          signingKey: sessionSigningKey,
          config: config,
          claim: claim,
          record: submissionSource,
          projectId: args.projectId,
          capturedAtMs: args.capturedAtMs,
          isOnline: args.isOnline,
          isForcedOffline: args.isForcedOffline,
          internetNullReasonHashHex: args.internetNullReasonHashHex,
        ),
      );
      final updated = await _updateAttestationRecord(
        record,
        suiTxDigest: submission.transactionDigest,
        suiObjectId: claim.userCapObjectId,
        suiSubmissionStatus: submission.status,
        suiErrorMessage: '',
        incrementAttempt: true,
        decryptedRecord: decryptedRecord,
      );
      // EP-04: pin the now-anchored file to its Trade3 target - same
      // fire-and-forget contract as the photo path above.
      if (updated.hasTrade3Target && updated.isAttestationAnchored) {
        unawaited(uploadRecordToTrade3(updated));
      }
      final verification = submission.verification;
      if (verification != null) {
        _attestationVerifications = {
          ..._attestationVerifications,
          record.captureId: AttestationChainVerificationRecord(
            state: verification.isVerified
                ? AttestationChainVerificationState.verified
                : AttestationChainVerificationState.mismatched,
            checkedAt: DateTime.now().toUtc(),
            transactionDigest: verification.transactionDigest,
            transactionStatus: verification.transactionStatus,
            photoHashMatches: verification.fileHashMatches,
            senderMatches: verification.senderMatches,
            projectIdMatches: verification.projectIdMatches,
            fileIdMatches: verification.fileIdMatches,
            timestampWithinTolerance: verification.timestampWithinTolerance,
            chainTimestamp: verification.chainTimestamp,
            failureReason: verification.failureReason,
          ),
        };
      }
      return updated;
    } on SponsorAttestationException catch (error) {
      debugPrint(
        '[SPONSOR][${record.captureId}] ${error.code}: '
        '${error.rawMessage ?? error.userMessage}',
      );
      return _updateAttestationRecord(
        record,
        suiObjectId: claim.userCapObjectId,
        suiSubmissionStatus: error.keepQueued
            ? 'PENDING_SUBMISSION'
            : 'FAILED_SUBMISSION',
        suiErrorMessage: error.userMessage,
        incrementAttempt: true,
        decryptedRecord: decryptedRecord,
      );
    } on PhotoAttestationException catch (error) {
      return _updateAttestationRecord(
        record,
        suiObjectId: claim.userCapObjectId,
        suiSubmissionStatus: _isNetworkClassFailure(error)
            ? 'PENDING_SUBMISSION'
            : 'FAILED_SUBMISSION',
        suiErrorMessage: error.userMessage,
        incrementAttempt: true,
        decryptedRecord: decryptedRecord,
      );
    } catch (error) {
      return _updateAttestationRecord(
        record,
        suiObjectId: claim.userCapObjectId,
        suiSubmissionStatus: _isNetworkClassFailure(error)
            ? 'PENDING_SUBMISSION'
            : 'FAILED_SUBMISSION',
        suiErrorMessage: 'The verification submission failed: $error',
        incrementAttempt: true,
        decryptedRecord: decryptedRecord,
      );
    }
  }

  String _attestationSubmissionFailureMessage(AttestationRecord record) {
    return switch (record.normalizedSuiSubmissionStatus) {
      'FAILED_NOT_CONFIGURED' =>
        'Verification is not configured for this app, so the record could not be submitted.',
      'FAILED_SUBMISSION' =>
        record.attestationErrorLabel ??
            'The verification submission failed. Check your connection and account balance, then try again later.',
      _ =>
        record.attestationErrorLabel ??
            'The verification submission did not complete.',
    };
  }

  Future<void> verifyAttestationOnChain(AttestationRecord capture) async {
    final config = _photoAttestationConfig;
    if (config == null || !config.isComplete) {
      _attestationVerifications = {
        ..._attestationVerifications,
        capture.captureId: AttestationChainVerificationRecord(
          state: AttestationChainVerificationState.failed,
          checkedAt: DateTime.now().toUtc(),
          transactionDigest: capture.suiTxDigest,
          transactionStatus: capture.suiSubmissionStatus,
          failureReason: 'Contract config is unavailable.',
        ),
      };
      notifyListeners();
      return;
    }

    final baseline = _localVerification(capture);
    if (!capture.isAttestationAnchored) {
      final existing = _attestationVerifications[capture.captureId];
      if (existing == null || existing.state != baseline.state) {
        _attestationVerifications = {
          ..._attestationVerifications,
          capture.captureId: baseline,
        };
        notifyListeners();
      }
      return;
    }

    _attestationVerifications = {
      ..._attestationVerifications,
      capture.captureId: AttestationChainVerificationRecord(
        state: AttestationChainVerificationState.pending,
        checkedAt: DateTime.now().toUtc(),
        transactionDigest: capture.suiTxDigest,
        transactionStatus: capture.suiSubmissionStatus,
      ),
    };
    notifyListeners();

    try {
      if (capture.isFile) {
        final result = await _photoAttestationService.verifyFileAttestation(
          config: config,
          capture: capture,
        );
        final shouldRetry =
            !result.isVerified &&
            _shouldRetryChainVerification(result.failureReason);
        if (shouldRetry && _scheduleVerificationRetry(capture)) {
          _attestationVerifications = {
            ..._attestationVerifications,
            capture.captureId: AttestationChainVerificationRecord(
              state: AttestationChainVerificationState.pending,
              checkedAt: DateTime.now().toUtc(),
              transactionDigest: result.transactionDigest,
              transactionStatus: result.transactionStatus,
              failureReason: result.failureReason,
            ),
          };
          notifyListeners();
          return;
        }
        _clearVerificationRetry(capture.captureId);
        _attestationVerifications = {
          ..._attestationVerifications,
          capture.captureId: AttestationChainVerificationRecord(
            state: result.isVerified
                ? AttestationChainVerificationState.verified
                : AttestationChainVerificationState.mismatched,
            checkedAt: DateTime.now().toUtc(),
            transactionDigest: result.transactionDigest,
            transactionStatus: result.transactionStatus,
            photoHashMatches: result.fileHashMatches,
            senderMatches: result.senderMatches,
            projectIdMatches: result.projectIdMatches,
            fileIdMatches: result.fileIdMatches,
            timestampWithinTolerance: result.timestampWithinTolerance,
            chainTimestamp: result.chainTimestamp,
            failureReason: result.failureReason,
          ),
        };
      } else {
        final result = await _photoAttestationService.verifyPhotoAttestation(
          config: config,
          capture: capture,
        );
        final shouldRetry =
            !result.isVerified &&
            _shouldRetryChainVerification(result.failureReason);
        if (shouldRetry && _scheduleVerificationRetry(capture)) {
          _attestationVerifications = {
            ..._attestationVerifications,
            capture.captureId: AttestationChainVerificationRecord(
              state: AttestationChainVerificationState.pending,
              checkedAt: DateTime.now().toUtc(),
              transactionDigest: result.transactionDigest,
              transactionStatus: result.transactionStatus,
              failureReason: result.failureReason,
            ),
          };
          notifyListeners();
          return;
        }
        _clearVerificationRetry(capture.captureId);
        _attestationVerifications = {
          ..._attestationVerifications,
          capture.captureId: AttestationChainVerificationRecord(
            state: result.isVerified
                ? AttestationChainVerificationState.verified
                : AttestationChainVerificationState.mismatched,
            checkedAt: DateTime.now().toUtc(),
            transactionDigest: result.transactionDigest,
            transactionStatus: result.transactionStatus,
            photoHashMatches: result.photoHashMatches,
            senderMatches: result.senderMatches,
            gpsMatches: result.gpsMatches,
            altitudeMatches: result.altitudeMatches,
            projectIdMatches: result.projectIdMatches,
            timestampWithinTolerance: result.timestampWithinTolerance,
            chainTimestamp: result.chainTimestamp,
            failureReason: result.failureReason,
          ),
        };
      }
    } catch (error) {
      // String-based, not the type-based classifier: getTransaction (see
      // sui_graphql_service.dart) throws a plain StateError with an
      // "...may not be indexed yet" message on indexer lag, which isn't a
      // SocketException/TimeoutException/http.ClientException by type, so
      // only the message-keyword check catches it.
      if (_shouldRetryChainVerification('$error') &&
          _scheduleVerificationRetry(capture)) {
        _attestationVerifications = {
          ..._attestationVerifications,
          capture.captureId: AttestationChainVerificationRecord(
            state: AttestationChainVerificationState.pending,
            checkedAt: DateTime.now().toUtc(),
            transactionDigest: capture.suiTxDigest,
            transactionStatus: capture.suiSubmissionStatus,
            failureReason: '$error',
          ),
        };
        notifyListeners();
        return;
      }
      _clearVerificationRetry(capture.captureId);
      // Reaching this catch block means the verification round-trip itself
      // never completed (network error, timeout, indexer lag, etc.) — it is
      // not evidence the on-chain attestation failed. A genuine on-chain
      // failure comes back as a normal (non-throwing) result with
      // transactionStatus != 'SUCCESS', handled separately above. So we
      // leave this as pending rather than flipping it to a hard "failed",
      // which previously caused the status to flash failed on every
      // exhausted retry even when the device simply had no connection.
      _attestationVerifications = {
        ..._attestationVerifications,
        capture.captureId: AttestationChainVerificationRecord(
          state: AttestationChainVerificationState.pending,
          checkedAt: DateTime.now().toUtc(),
          transactionDigest: capture.suiTxDigest,
          transactionStatus: capture.suiSubmissionStatus,
          failureReason:
              'Could not reach the network to verify this record. '
              'It will be re-checked automatically once a connection is '
              'available. ($error)',
        ),
      };
    }
    notifyListeners();
  }

  bool _shouldRetryChainVerification(String? failureReason) {
    return looksLikeTransientNetworkFailure(failureReason);
  }

  bool _scheduleVerificationRetry(AttestationRecord capture) {
    final captureId = capture.captureId;
    final attempt = (_verificationRetryCounts[captureId] ?? 0) + 1;
    const maxAttempts = 5;
    if (attempt > maxAttempts) {
      return false;
    }
    _verificationRetryCounts = {
      ..._verificationRetryCounts,
      captureId: attempt,
    };

    final delay = Duration(seconds: attempt * 3);
    Future<void>.delayed(delay, () async {
      final latest = _attestationHistory
          .where((item) => item.captureId == captureId)
          .firstOrNull;
      if (latest == null || !latest.isAttestationAnchored) {
        _clearVerificationRetry(captureId);
        return;
      }
      await verifyAttestationOnChain(latest);
    });

    return true;
  }

  void _clearVerificationRetry(String captureId) {
    if (!_verificationRetryCounts.containsKey(captureId)) {
      return;
    }
    final next = {..._verificationRetryCounts};
    next.remove(captureId);
    _verificationRetryCounts = next;
  }

  Future<void> verifyAttestationsOnChain(
    Iterable<AttestationRecord> captures,
  ) async {
    for (final capture in captures) {
      final current = _attestationVerifications[capture.captureId];
      if (current?.isVerified == true) {
        continue;
      }
      unawaited(verifyAttestationOnChain(capture));
    }
  }

  AttestationChainVerificationRecord _localVerification(
    AttestationRecord capture,
  ) {
    if (capture.isAttestationAnchored) {
      return AttestationChainVerificationRecord(
        state: AttestationChainVerificationState.pending,
        checkedAt: DateTime.now().toUtc(),
        transactionDigest: capture.suiTxDigest,
        transactionStatus: capture.suiSubmissionStatus,
      );
    }
    if (capture.isAttestationPending) {
      return AttestationChainVerificationRecord(
        state: AttestationChainVerificationState.pending,
        checkedAt: DateTime.now().toUtc(),
        transactionDigest: capture.suiTxDigest,
        transactionStatus: capture.suiSubmissionStatus,
      );
    }
    return AttestationChainVerificationRecord(
      state: AttestationChainVerificationState.failed,
      checkedAt: DateTime.now().toUtc(),
      transactionDigest: capture.suiTxDigest,
      transactionStatus: capture.suiSubmissionStatus,
      failureReason: capture.suiSubmissionStatus,
    );
  }

  /// Seeds/refreshes the local (optimistic, not-yet-on-chain-checked)
  /// verification entry for [capture]. Only reuses whatever's already
  /// cached for this captureId when that entry reflects a *real* resolved
  /// check (verified/mismatched/failed from an actual verifyAttestationOnChain
  /// call) - never when it's itself just a local pending placeholder, since
  /// that placeholder was seeded against whatever suiSubmissionStatus held
  /// at the time and goes stale the moment that status changes (e.g. a
  /// PENDING_SUBMISSION row that a queue retry just resolved to
  /// SUCCESS/FAILED_SUBMISSION - reusing the old placeholder verbatim would
  /// keep showing "PENDING" in History forever, since nothing else was
  /// ever going to overwrite it).
  AttestationChainVerificationRecord _seedVerificationFor(
    AttestationRecord capture,
  ) {
    final existing = _attestationVerifications[capture.captureId];
    if (existing != null && !existing.isPending) {
      return existing;
    }
    return _localVerification(capture);
  }

  Future<AttestationRecord> _updateAttestationRecord(
    AttestationRecord record, {
    String? suiTxDigest,
    String? suiObjectId,
    String? suiSubmissionStatus,
    String? suiErrorMessage,
    // App-local only, never submitted on-chain (migrations.dart version-12).
    // Set true from _submitPhotoAttestation/_submitFileAttestation whenever
    // they actually make a network attempt (success or failure alike) -
    // never from the offline-skip path, which never tried at all.
    bool incrementAttempt = false,
    // Offline-queue at-rest encryption (§7.3): the rehydrated stand-in
    // used to read real values at submission time when `record` came off
    // the queue with its plaintext columns blanked. Only used here to
    // *declassify* - see the anchored check below.
    AttestationRecord? decryptedRecord,
    // Trade3 pinning (EP-04, migrations.dart version-14): outcome updates
    // from uploadRecordToTrade3. The target ids themselves are immutable
    // after capture.
    String? trade3UploadStatus,
    String? trade3ErrorMessage,
    String? trade3DocumentId,
    String? trade3IpfsCid,
  }) async {
    AttestationRecord buildFrom(
      AttestationRecord plaintextSource, {
      required bool clearEncryption,
    }) {
      return AttestationRecord(
        captureId: record.captureId,
        capturedAt: record.capturedAt,
        submittedAt: record.submittedAt,
        imagePath: record.imagePath,
        imageSha256: plaintextSource.imageSha256,
        signatureBase64: plaintextSource.signatureBase64,
        walletAddress: record.walletAddress,
        publicKeyHex: record.publicKeyHex,
        proofPayload: plaintextSource.proofPayload,
        suiTxDigest: suiTxDigest ?? record.suiTxDigest,
        suiObjectId: suiObjectId ?? record.suiObjectId,
        suiSubmissionStatus: suiSubmissionStatus ?? record.suiSubmissionStatus,
        suiErrorMessage: suiErrorMessage ?? record.suiErrorMessage,
        projectId: record.projectId,
        tags: record.tags,
        note: record.note,
        assetType: record.assetType,
        fileName: record.fileName,
        mimeType: record.mimeType,
        fileSizeBytes: record.fileSizeBytes,
        fileExtension: record.fileExtension,
        previewKind: record.previewKind,
        storageMode: record.storageMode,
        isOnline: plaintextSource.isOnline,
        isForcedOffline: plaintextSource.isForcedOffline,
        internetNullReason: plaintextSource.internetNullReason,
        internetNullReasonHash: plaintextSource.internetNullReasonHash,
        hasGps: plaintextSource.hasGps,
        isGpsForcedNull: plaintextSource.isGpsForcedNull,
        gpsNullReason: plaintextSource.gpsNullReason,
        gpsNullReasonHash: plaintextSource.gpsNullReasonHash,
        submissionAttemptCount: incrementAttempt
            ? record.submissionAttemptCount + 1
            : record.submissionAttemptCount,
        lastAttemptAt: incrementAttempt
            ? DateTime.now().toUtc()
            : record.lastAttemptAt,
        encryptedPayload: clearEncryption ? null : record.encryptedPayload,
        payloadIv: clearEncryption ? null : record.payloadIv,
        wrappedDataKey: clearEncryption ? null : record.wrappedDataKey,
        trade3TransactionId: record.trade3TransactionId,
        trade3PaymentScheduleId: record.trade3PaymentScheduleId,
        trade3UploadStatus: trade3UploadStatus ?? record.trade3UploadStatus,
        trade3ErrorMessage: trade3ErrorMessage ?? record.trade3ErrorMessage,
        trade3DocumentId: trade3DocumentId ?? record.trade3DocumentId,
        trade3IpfsCid: trade3IpfsCid ?? record.trade3IpfsCid,
        isRestored: record.isRestored,
      );
    }

    var updated = buildFrom(record, clearEncryption: false);
    // Offline-queue at-rest encryption (§7.3): once a previously-encrypted
    // row is actually anchored on-chain, tamper protection no longer
    // serves a purpose - declassify it (restore the real plaintext columns
    // from the decrypted payload, drop the now-redundant ciphertext) so
    // history/detail UI shows real values instead of the placeholder
    // blanks it was persisted with while still queued. A row that didn't
    // anchor this attempt (still pending, or a definite rejection) stays
    // exactly as blank as it was - only a confirmed on-chain anchor earns
    // this.
    if (record.isEncryptedAtRest &&
        decryptedRecord != null &&
        updated.isAttestationAnchored) {
      debugPrint(
        '$_queueEncryptionLogTag[${record.captureId}] declassified status=${updated.suiSubmissionStatus}',
      );
      updated = buildFrom(decryptedRecord, clearEncryption: true);
    }
    if (updated.isFile) {
      final uploadedFile = UploadedFileRecord.fromAttestationRecord(updated);
      await _dataControllers.uploadedFile.saveUploadedFile(
        uploadedFile.toJson(),
      );
      _lastUploadedFile = uploadedFile;
      _uploadedFileHistory = [
        uploadedFile,
        ..._uploadedFileHistory.where(
          (item) => item.uploadedFileId != uploadedFile.uploadedFileId,
        ),
      ]..sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
    } else {
      final photoCapture = PhotoCaptureRecord.fromAttestationRecord(updated);
      await _dataControllers.photoCapture.savePhotoCapture(
        photoCapture.toJson(),
      );
      _lastPhotoCapture = photoCapture;
      _photoCaptureHistory = [
        photoCapture,
        ..._photoCaptureHistory.where(
          (item) => item.photoCaptureId != photoCapture.photoCaptureId,
        ),
      ]..sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
    }
    _syncAttestationHistory();
    _lastAttestation = ownAttestationHistory.firstOrNull;
    return updated;
  }

  void _syncAttestationHistory() {
    _attestationHistory = [
      ..._photoCaptureHistory.map((item) => item.toAttestationRecord()),
      ..._uploadedFileHistory.map((item) => item.toAttestationRecord()),
    ]..sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
  }

  String _generateProjectId(String title) {
    final random = Random.secure();

    while (true) {
      final bytes = List<int>.generate(16, (_) => random.nextInt(256));
      bytes[6] = (bytes[6] & 0x0f) | 0x40;
      bytes[8] = (bytes[8] & 0x3f) | 0x80;

      final hex = bytes
          .map((value) => value.toRadixString(16).padLeft(2, '0'))
          .join();
      final candidate = [
        hex.substring(0, 8),
        hex.substring(8, 12),
        hex.substring(12, 16),
        hex.substring(16, 20),
        hex.substring(20, 32),
      ].join('-');

      final exists = _projects.any((project) => project.projectId == candidate);
      if (!exists) {
        return candidate;
      }
    }
  }

  void _applySecureInitializationState(SecureInitializationState state) {
    _hasCompletedRegistration = state.hasCompletedRegistration;
    _deviceRegistration = state.deviceRegistration;
    _identity = state.identity;
    _photoAttestationClaim = state.photoAttestationClaim;
    _biometricBinding = state.biometricBinding;
    _biometricGatePayload = state.biometricGatePayload;
    _resetNotice = state.resetNotice;
    _clearLocalSessionState();
  }

  ActionResult _toActionResult<T>(SecureOperationResult<T> result) {
    if (result.isSuccess) {
      return const ActionResult.success();
    }
    if (result.code != null) {
      return ActionResult.failureWithCode(
        result.code!,
        result.message ?? 'Operation failed.',
      );
    }
    return ActionResult.failure(result.message ?? 'Operation failed.');
  }

  void _clearLocalBiometricSessionState({bool clearIdentity = false}) {
    _biometricBinding = null;
    _biometricGatePayload = null;
    _clearLocalSessionState();
    if (clearIdentity) {
      _identity = null;
    }
  }

  void _clearLocalSessionState() {
    _sessionTicker?.cancel();
    _sessionTicker = null;
    _sessionSigningKey = null;
    _session = null;
    // Tearing down the signing session (biometric invalidation, account
    // reset/deletion) also tears down the independent §7.3 queue-unlock
    // window - there's no scenario where the former goes away but the
    // latter should keep decrypted data alive.
    _lockQueue(reason: 'session_cleared');
  }

  void _syncSessionTicker() {
    _sessionTicker?.cancel();
    final session = _session;
    if (session == null || !session.isActive) {
      _sessionTicker = null;
      return;
    }

    _sessionTicker = Timer.periodic(const Duration(seconds: 1), (timer) async {
      if (!hasActiveSession) {
        timer.cancel();
        await endSession();
        return;
      }
      notifyListeners();
    });
  }

  // Offline-queue at-rest encryption (§7.3): the 5-minute decrypted-queue
  // window, independent of _syncSessionTicker above.
  void _syncQueueUnlockTicker() {
    _queueUnlockTicker?.cancel();
    if (_queueUnlockExpiresAt == null) {
      _queueUnlockTicker = null;
      return;
    }

    _queueUnlockTicker = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!isQueueUnlocked) {
        timer.cancel();
        _lockQueue(reason: 'ticker_expired');
        return;
      }
      notifyListeners();
    });
  }

  /// Destroys every decrypted queue payload, the queue-scoped signing key,
  /// and cancels the unlock window. Called when the 5-minute ticker fires,
  /// immediately once the queue drains to zero mid-sweep
  /// (`retryPendingAttestations`), and whenever the general signing
  /// session is torn down (`_clearLocalSessionState`).
  void _lockQueue({required String reason}) {
    if (_decryptedQueuePayloads.isEmpty &&
        _queueUnlockExpiresAt == null &&
        _queueSigningKey == null) {
      return;
    }
    debugPrint(
      '$_queueEncryptionLogTag lock_triggered reason=$reason cleared=${_decryptedQueuePayloads.length}',
    );
    _decryptedQueuePayloads.clear();
    _queueSigningKey = null;
    _queueUnlockTicker?.cancel();
    _queueUnlockTicker = null;
    _queueUnlockExpiresAt = null;
    notifyListeners();
  }
}
