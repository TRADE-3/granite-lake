import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:go_router/go_router.dart';

import '../../../app.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/state/granite_lake_controller.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/utils/verified_email.dart';

Color get _detailActionFill => AppColors.actionFill;
Color get _detailActionText => AppColors.actionText;
Color get _detailPanel => AppColors.surface;
Color get _detailPanelBorder => AppColors.border;
Color get _detailTelemetryScrim => AppColors.scrim;
Color get _detailHeaderBorder => AppColors.border;
Color get _detailMutedText => AppColors.textSecondary;
Color get _detailCorner => AppColors.borderActive;

class CaptureDetailScreen extends StatefulWidget {
  const CaptureDetailScreen({super.key, required this.record});

  final AttestationRecord record;

  @override
  State<CaptureDetailScreen> createState() => _CaptureDetailScreenState();
}

class _CaptureDetailScreenState extends State<CaptureDetailScreen> {
  bool _isSavingFile = false;
  bool _verificationRequested = false;

  // Trade3 pin (EP-04) status labels for the detail cells above.
  String _trade3PinValue(AttestationRecord record) {
    if (record.trade3UploadStatus?.toUpperCase() == 'UPLOADED') {
      final documentId = record.trade3DocumentId ?? '';
      final cid = record.trade3IpfsCid ?? '';
      final parts = [
        'PINNED',
        if (documentId.isNotEmpty) 'doc $documentId',
        if (cid.isNotEmpty) cid,
      ];
      return parts.join(' // ');
    }
    if (record.isTrade3UploadFailed) {
      final message = record.trade3ErrorMessage?.trim() ?? '';
      return message.isEmpty
          ? 'FAILED // not retried automatically.'
          : 'FAILED // $message';
    }
    return 'PENDING // uploads with connectivity.';
  }

  String? _trade3PinAccent(AttestationRecord record) {
    if (record.trade3UploadStatus?.toUpperCase() == 'UPLOADED') {
      return 'PINNED';
    }
    if (record.isTrade3UploadFailed) {
      return 'FAILED';
    }
    return 'PENDING';
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_verificationRequested) {
      return;
    }
    _verificationRequested = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      GraniteLakeScope.of(context).verifyAttestationOnChain(widget.record);
    });
  }

  Future<void> _copyProofBundle() async {
    final controller = GraniteLakeScope.of(context);
    final record =
        controller.attestationHistory
            .where((capture) => capture.captureId == widget.record.captureId)
            .firstOrNull ??
        widget.record;
    final proofPayload = record.proofPayload;
    final payload = [
      'Asset ID: ${record.captureId}',
      'Asset Type: ${record.assetTypeLabel}',
      'Asset Name: ${record.assetName}',
      'Captured At: ${record.capturedAt.toIso8601String()}',
      'Submitted At: ${record.effectiveSubmittedAt.toIso8601String()}',
      'Project: ${record.displayProject}',
      if (record.isFile) 'Domain: ${record.domainLabel}',
      if (record.tags.isNotEmpty) 'Tags: ${record.tags.join(', ')}',
      if (record.note?.trim().isNotEmpty == true)
        'Note: ${record.note!.trim()}',
      'File Hash: ${record.contentSha256}',
      record.isRestored
          ? 'Restored: file not on this device'
          : 'Local Path: ${record.localAssetPath}',
      if (proofPayload.readString('sessionStartedAt') != null)
        'Session Started: ${proofPayload.readString('sessionStartedAt')}',
      if (proofPayload.readString('sessionExpiresAt') != null)
        'Session Expires: ${proofPayload.readString('sessionExpiresAt')}',
      'Secure ID: ${record.walletAddress}',
      'Submission ID: ${record.suiTxDigest}',
      'Submission Status: ${record.suiSubmissionStatus}',
      if (record.attestationErrorLabel != null)
        'Verification Error: ${record.attestationErrorLabel}',
    ].join('\n');

    await Clipboard.setData(ClipboardData(text: payload));
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Capture details copied')));
  }

  Future<void> _handleAssetAction(AttestationRecord record) async {
    final assetFile = File(record.localAssetPath);
    if (!await assetFile.exists()) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('Stored asset is unavailable')),
        );
      return;
    }

    setState(() => _isSavingFile = true);
    try {
      final bytes = await assetFile.readAsBytes();

      // Sanity check before handing bytes off to either export path: catches
      // a corrupted/tampered internal copy before it's exported, regardless
      // of which path below actually writes it.
      if (!record.isEncryptedAtRest && record.contentSha256.isNotEmpty) {
        final digest = await Sha256().hash(bytes);
        if (_hex(digest.bytes) != record.contentSha256) {
          if (!mounted) {
            return;
          }
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              const SnackBar(
                content: Text(
                  'Stored asset failed integrity check — save aborted',
                ),
              ),
            );
          return;
        }
      }

      if (record.isFile) {
        final savedPath = await FilePicker.platform.saveFile(
          dialogTitle: 'Save file',
          fileName: record.assetName,
          bytes: bytes,
          type: FileType.any,
        );
        if (!mounted) {
          return;
        }
        if (savedPath == null) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              const SnackBar(content: Text('File save cancelled')),
            );
          return;
        }
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text('File saved')));
        return;
      }

      // Images go to the gallery via Gal.putImage rather than SAF. GPS EXIF
      // is now stripped at capture time (granite_lake_capture_workflow_
      // service.dart), which was the confirmed source of gallery-save hash
      // drift (Android's MediaStore location redaction) - with that gone,
      // there's nothing left in the file for the OS to rewrite on insert.
      await Gal.putImage(assetFile.path, album: AppConstants.appTitle);
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Image saved to gallery')));
    } catch (_) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Failed to save asset')));
    } finally {
      if (mounted) {
        setState(() => _isSavingFile = false);
      }
    }
  }

  Future<void> _composeEmail(AttestationRecord record) => composeVerifiedEmail(
    context,
    record,
    location: record.isPhoto ? _geospatialValue(record.proofPayload) : null,
  );

  String _hex(List<int> bytes) {
    final buffer = StringBuffer();
    for (final byte in bytes) {
      buffer.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  @override
  Widget build(BuildContext context) {
    final controller = GraniteLakeScope.of(context);
    final record =
        controller.attestationHistory
            .where((capture) => capture.captureId == widget.record.captureId)
            .firstOrNull ??
        widget.record;
    final verification = controller.attestationVerificationFor(
      record.captureId,
    );
    final proofPayload = record.proofPayload;
    final imageFile = File(record.localAssetPath);
    final verificationStyle = _verificationStyle(record, verification);
    final title = record.note?.trim().isNotEmpty == true
        ? record.note!.trim()
        : record.displayTitle;
    final captureLabel = record.captureId;
    final headerLabel = _headerLabel(proofPayload);
    final overlayStats = _overlayStats(record, proofPayload);

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Container(
              height: 64,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: _detailHeaderBorder)),
              ),
              child: Row(
                children: [
                  IconButton(
                    onPressed: () => context.pop(),
                    icon: const Icon(
                      Icons.arrow_back_rounded,
                      color: Color(0xFF7D8196),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      headerLabel,
                      style: AppTextStyles.labelLarge.copyWith(
                        color: _detailMutedText,
                        letterSpacing: 1.8,
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      border: Border.all(color: AppColors.borderActive),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'AUTHENTICATED',
                      style: AppTextStyles.labelSmall.copyWith(
                        color: AppColors.textSecondary,
                        letterSpacing: 1.1,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AspectRatio(
                      aspectRatio: 16 / 9,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Container(
                            color: AppColors.surfaceElevated,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (record.hasVisualPreview)
                                  Image.file(
                                    imageFile,
                                    fit: BoxFit.contain,
                                    errorBuilder: (context, error, stackTrace) {
                                      return _FilePreviewPlaceholder(
                                        record: record,
                                      );
                                    },
                                  )
                                else
                                  _FilePreviewPlaceholder(record: record),
                                IgnorePointer(
                                  child: CustomPaint(
                                    painter: _PreviewFramePainter(),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Positioned(
                            left: 24,
                            right: 24,
                            bottom: 22,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: _detailTelemetryScrim,
                              ),
                              child: Wrap(
                                spacing: 14,
                                runSpacing: 4,
                                children: [
                                  for (final stat in overlayStats)
                                    _OverlayStat(
                                      label: stat.label,
                                      value: stat.value,
                                      highlight: stat.highlight,
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (record.isRestored)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                        child: Text(
                          'RESTORED. This record was rebuilt after a wallet '
                          'import. The file is not on this device.',
                          style: AppTextStyles.bodySmall.copyWith(
                            color: AppColors.statusEncrypt,
                            height: 1.4,
                          ),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${record.assetTypeLabel} ID: #$captureLabel',
                            style: AppTextStyles.headlineLarge.copyWith(
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            title.toUpperCase(),
                            style: AppTextStyles.labelLarge.copyWith(
                              color: _detailMutedText,
                              letterSpacing: 1.2,
                            ),
                          ),
                          const SizedBox(height: 18),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton.icon(
                              onPressed: _copyProofBundle,
                              style: ElevatedButton.styleFrom(
                                backgroundColor: _detailActionFill,
                                foregroundColor: _detailActionText,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                  vertical: 18,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                elevation: 0,
                              ),
                              icon: const Icon(
                                Icons.description_outlined,
                                size: 20,
                              ),
                              label: Text(
                                'COPY PROOF BUNDLE',
                                style: AppTextStyles.buttonText.copyWith(
                                  color: _detailActionText,
                                  letterSpacing: 1.1,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              onPressed: _isSavingFile
                                  ? null
                                  : () => _handleAssetAction(record),
                              style: OutlinedButton.styleFrom(
                                side: BorderSide(color: _detailPanelBorder),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                  vertical: 16,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(6),
                                ),
                              ),
                              icon: _isSavingFile
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(
                                      Icons.download_rounded,
                                      size: 18,
                                    ),
                              label: Text(
                                record.isFile
                                    ? _isSavingFile
                                          ? 'SAVING FILE'
                                          : 'SAVE TO FILES'
                                    : _isSavingFile
                                    ? 'SAVING IMAGE'
                                    : 'DOWNLOAD CAPTURED IMAGE',
                                style: AppTextStyles.buttonText.copyWith(
                                  color: AppColors.textPrimary,
                                  letterSpacing: 1.1,
                                ),
                              ),
                            ),
                          ),
                          if (record.isAttestationAnchored) ...[
                            const SizedBox(height: 14),
                            SizedBox(
                              width: double.infinity,
                              child: OutlinedButton.icon(
                                onPressed: () => _composeEmail(record),
                                style: OutlinedButton.styleFrom(
                                  side: BorderSide(color: _detailPanelBorder),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 18,
                                    vertical: 16,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                ),
                                icon: const Icon(
                                  Icons.mail_outline_rounded,
                                  size: 18,
                                ),
                                label: Text(
                                  'EMAIL VERIFIED ${record.isFile ? 'FILE' : 'PHOTO'}',
                                  style: AppTextStyles.buttonText.copyWith(
                                    color: AppColors.textPrimary,
                                    letterSpacing: 1.1,
                                  ),
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(height: 20),
                          Container(height: 1, color: _detailHeaderBorder),
                          const SizedBox(height: 18),
                          Container(
                            decoration: BoxDecoration(
                              color: _detailPanel,
                              border: Border.all(color: _detailPanelBorder),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Column(
                              children: [
                                _DetailCell(
                                  label: 'ASSET_TYPE',
                                  value: record.assetTypeLabel,
                                ),
                                _DetailCell(
                                  label: 'ASSET_NAME',
                                  value: record.assetName,
                                  canCopy: true,
                                  copyValue: record.assetName,
                                ),
                                _DetailCell(
                                  label: 'PROJECT_SOURCE',
                                  value: record.displayProject.toUpperCase(),
                                ),
                                if (record.isFile)
                                  _DetailCell(
                                    label: 'DOMAIN_SCOPE',
                                    value: record.domainLabel,
                                    canCopy: true,
                                    copyValue: record.domainLabel,
                                  ),
                                if (record.hasTrade3Target) ...[
                                  _DetailCell(
                                    label: 'TRADE3_TARGET',
                                    value:
                                        '${record.trade3TransactionId} / ${record.trade3PaymentScheduleId}',
                                    accent: _trade3PinAccent(record),
                                  ),
                                  _DetailCell(
                                    label: 'TRADE3_PIN',
                                    value: _trade3PinValue(record),
                                    canCopy:
                                        (record.trade3IpfsCid ?? '').isNotEmpty,
                                    copyValue: record.trade3IpfsCid,
                                  ),
                                ],
                                _DetailCell(
                                  label: 'CAPTURED_AT',
                                  value:
                                      '${record.capturedAt.millisecondsSinceEpoch / 1000} // ${record.capturedAt.toIso8601String()}',
                                ),
                                _DetailCell(
                                  label: 'LOCAL_QUEUED_AT',
                                  value:
                                      '${record.effectiveSubmittedAt.millisecondsSinceEpoch / 1000} // ${record.effectiveSubmittedAt.toIso8601String()}',
                                  accent: 'DEVICE_CLOCK_ONLY',
                                ),
                                _DetailCell(
                                  label: 'VERIFIED_AT',
                                  value: verification?.chainTimestamp != null
                                      ? '${verification!.chainTimestamp!.millisecondsSinceEpoch / 1000} // ${verification.chainTimestamp!.toIso8601String()}'
                                      : 'Not yet confirmed.',
                                ),
                                _DetailCell(
                                  label: 'IS_ONLINE',
                                  value: record.isEncryptedAtRest
                                      ? 'Hidden until submitted'
                                      : (record.isOnline ? 'TRUE' : 'FALSE'),
                                  accent: record.isEncryptedAtRest
                                      ? 'PENDING'
                                      : null,
                                ),
                                _DetailCell(
                                  label: 'IS_FORCED_OFFLINE',
                                  value: record.isEncryptedAtRest
                                      ? 'Hidden until submitted'
                                      : (record.isForcedOffline
                                            ? 'TRUE'
                                            : 'FALSE'),
                                  accent: record.isEncryptedAtRest
                                      ? 'PENDING'
                                      : null,
                                ),
                                if (record.internetNullReason
                                        ?.trim()
                                        .isNotEmpty ==
                                    true)
                                  _DetailCell(
                                    label: 'INTERNET_NULL_REASON',
                                    value: record.internetNullReason!.trim(),
                                    canCopy: true,
                                    copyValue: record.internetNullReason!
                                        .trim(),
                                  ),
                                if (record.internetNullReasonHash
                                        ?.trim()
                                        .isNotEmpty ==
                                    true)
                                  _DetailCell(
                                    label: 'INTERNET_NULL_REASON_HASH',
                                    value: record.internetNullReasonHash!,
                                    canCopy: true,
                                    copyValue: record.internetNullReasonHash!,
                                  ),
                                if (record.isPhoto)
                                  _DetailCell(
                                    label: 'HAS_GPS',
                                    value: record.isEncryptedAtRest
                                        ? 'Hidden until submitted'
                                        : (record.hasGps ? 'TRUE' : 'FALSE'),
                                    accent: record.isEncryptedAtRest
                                        ? 'PENDING'
                                        : null,
                                  ),
                                if (record.isPhoto)
                                  _DetailCell(
                                    label: 'IS_GPS_FORCED_NULL',
                                    value: record.isEncryptedAtRest
                                        ? 'Hidden until submitted'
                                        : (record.isGpsForcedNull
                                              ? 'TRUE'
                                              : 'FALSE'),
                                    accent: record.isEncryptedAtRest
                                        ? 'PENDING'
                                        : null,
                                  ),
                                if (record.isPhoto &&
                                    record.gpsNullReason?.trim().isNotEmpty ==
                                        true)
                                  _DetailCell(
                                    label: 'GPS_NULL_REASON',
                                    value: record.gpsNullReason!.trim(),
                                    canCopy: true,
                                    copyValue: record.gpsNullReason!.trim(),
                                  ),
                                if (record.isPhoto &&
                                    record.gpsNullReasonHash
                                            ?.trim()
                                            .isNotEmpty ==
                                        true)
                                  _DetailCell(
                                    label: 'GPS_NULL_REASON_HASH',
                                    value: record.gpsNullReasonHash!,
                                    canCopy: true,
                                    copyValue: record.gpsNullReasonHash!,
                                  ),
                                _DetailCell(
                                  label: 'SHA256_CONTENT_HASH',
                                  value: record.contentSha256,
                                  canCopy: true,
                                  copyValue: record.contentSha256,
                                ),
                                _DetailCell(
                                  label: 'LOCAL_ASSET_PATH',
                                  value: record.isRestored
                                      ? 'Restored: not on this device'
                                      : record.localAssetPath,
                                ),
                                if (record.isFile)
                                  _DetailCell(
                                    label: 'FILE_METADATA',
                                    value:
                                        '${record.formattedFileSize} // ${record.mimeTypeLabel} // ${record.extensionLabel.isEmpty ? 'N/A' : record.extensionLabel}',
                                  ),
                                if (record.isFile)
                                  _DetailCell(
                                    label: 'STORAGE_MODE',
                                    value: record.storageModeLabel,
                                  ),
                                if (record.isPhoto)
                                  _DetailCell(
                                    label: 'GEOSPATIAL_COORDINATES',
                                    value: _geospatialValue(proofPayload),
                                    accent: _geospatialAccent(proofPayload),
                                  ),
                                if (!record.isPhoto)
                                  _DetailCell(
                                    label: 'GEOSPATIAL_COORDINATES',
                                    value: 'Not captured for uploaded files.',
                                    accent: 'NOT_APPLICABLE',
                                  ),
                                _DetailCell(
                                  label: 'INVESTIGATOR_FIELD_NOTES',
                                  value: record.note?.trim().isNotEmpty == true
                                      ? record.note!.trim()
                                      : 'No investigator notes were provided.',
                                ),
                                // Only older records carry tags.
                                if (record.tags.isNotEmpty)
                                  _DetailCell(
                                    label: 'TAGS',
                                    value: record.tags.join(' • '),
                                  ),
                                _DetailCell(
                                  label: 'SECURE_ID',
                                  value: record.walletAddress,
                                  canCopy: true,
                                  copyValue: record.walletAddress,
                                ),
                                _DetailCell(
                                  label: 'SUBMISSION_ID',
                                  value: record.suiTxDigest,
                                  canCopy: true,
                                  copyValue: record.suiTxDigest,
                                ),
                                _DetailCell(
                                  label: 'SUBMISSION_STATUS',
                                  value: record.suiSubmissionStatus,
                                  canCopy: true,
                                  copyValue: record.suiSubmissionStatus,
                                ),
                                _DetailCell(
                                  label: 'RETRY_COUNT',
                                  value: '${record.submissionAttemptCount}',
                                ),
                                _DetailCell(
                                  label: 'LAST_ATTEMPTED_AT',
                                  value: record.lastAttemptAt != null
                                      ? '${record.lastAttemptAt!.millisecondsSinceEpoch / 1000} // ${record.lastAttemptAt!.toIso8601String()}'
                                      : 'No submission attempt yet.',
                                ),
                                if (record.attestationErrorLabel != null)
                                  _DetailCell(
                                    label: 'VERIFICATION_ERROR',
                                    value: record.attestationErrorLabel!,
                                    canCopy: true,
                                    copyValue: record.attestationErrorLabel!,
                                  ),
                                if (proofPayload.readString(
                                          'sessionStartedAt',
                                        ) !=
                                        null ||
                                    proofPayload.readString(
                                          'sessionExpiresAt',
                                        ) !=
                                        null)
                                  _DetailCell(
                                    label: 'SESSION_WINDOW',
                                    value:
                                        '${proofPayload.readString('sessionStartedAt') ?? 'Unknown'}  //  ${proofPayload.readString('sessionExpiresAt') ?? 'Unknown'}',
                                    showDivider: false,
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 16,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.statusActive.withAlpha(10),
                              border: Border.all(
                                color: AppColors.statusActive.withAlpha(42),
                              ),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  Icons.verified_rounded,
                                  color: verificationStyle.$2,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  'VERIFICATION STATUS: ${verificationStyle.$1}',
                                  style: AppTextStyles.labelMedium.copyWith(
                                    color: verificationStyle.$2,
                                    letterSpacing: 1,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          Container(
                            decoration: BoxDecoration(
                              color: _detailPanel,
                              border: Border.all(color: _detailPanelBorder),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Column(
                              children: [
                                _DetailCell(
                                  label: 'FILE HASH MATCH',
                                  value: _verificationValue(
                                    verification?.contentHashMatches,
                                  ),
                                ),
                                _DetailCell(
                                  label: 'SENDER MATCH',
                                  value: _verificationValue(
                                    verification?.senderMatches,
                                  ),
                                ),
                                if (record.isPhoto)
                                  _DetailCell(
                                    label: 'GPS MATCH',
                                    value: _verificationValue(
                                      verification?.gpsMatches,
                                    ),
                                  ),
                                if (record.isPhoto)
                                  _DetailCell(
                                    label: 'ALTITUDE MATCH',
                                    value: _verificationValue(
                                      verification?.altitudeMatches,
                                    ),
                                  ),
                                if (record.isFile)
                                  _DetailCell(
                                    label: 'FILE ID MATCH',
                                    value: _verificationValue(
                                      verification?.fileIdMatches,
                                    ),
                                  ),
                                _DetailCell(
                                  label: 'PROJECT MATCH',
                                  value: _verificationValue(
                                    verification?.projectIdMatches,
                                  ),
                                ),
                                _DetailCell(
                                  label: 'SUBMISSION TIME MATCH',
                                  value: _verificationValue(
                                    verification?.timestampWithinTolerance,
                                  ),
                                ),
                                _DetailCell(
                                  label: 'VERIFIED AT',
                                  value:
                                      verification?.chainTimestamp
                                          ?.toIso8601String() ??
                                      'Verification time unavailable',
                                ),
                                _DetailCell(
                                  label: 'VERIFICATION RESULT',
                                  value:
                                      verification?.failureReason ??
                                      verification?.transactionStatus ??
                                      'Verification has not completed yet.',
                                  showDivider: false,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _headerLabel(AttestationProofPayload proofPayload) {
    final appName =
        proofPayload.readString('appName')?.trim().isNotEmpty == true
        ? proofPayload.readString('appName')!
        : AppConstants.appName;
    final appVersion =
        proofPayload.readString('appVersion')?.trim().isNotEmpty == true
        ? proofPayload.readString('appVersion')!
        : AppConstants.appVersion;
    return '${appName.toUpperCase().replaceAll(' ', '_')}_${appVersion.toLowerCase()}';
  }

  (String, Color) _verificationStyle(
    AttestationRecord record,
    AttestationChainVerificationRecord? verification,
  ) {
    // The transaction's own on-chain success is ground truth - it must take
    // priority over the local verification placeholder, which starts every
    // anchored record at a "pending" state until a live check confirms it
    // (see GraniteLakeController._localVerification). Without connectivity,
    // that check can never complete, which previously left an already-
    // anchored capture displaying PENDING indefinitely. Only a verification
    // that actually resolved to a genuine mismatch/failure should downgrade
    // an anchored capture - never the mere absence of a completed check.
    if (record.isAttestationAnchored) {
      if (verification != null &&
          !verification.isVerified &&
          !verification.isPending) {
        // Landed on-chain fine - this is a mismatch found by a later,
        // separate check, not a submission problem.
        return ('MISMATCH', AppColors.statusError);
      }
      return ('CONFIRMED', AppColors.statusActive);
    }
    if (record.isAttestationPending) {
      return ('PENDING', AppColors.primary);
    }
    // Offline-queue at-rest encryption (§7.3): distinct from a submission
    // failure - the chain was never involved, this row's own locally
    // stored data failed its integrity check on decrypt.
    if (record.isTamperDetected) {
      return ('TAMPER DETECTED', AppColors.statusError);
    }
    // Not anchored and not pending: the transaction itself never made it
    // on-chain (FAILED_SUBMISSION/FAILED_NOT_CONFIGURED).
    return ('SUBMIT FAILED', AppColors.statusError);
  }

  String _verificationValue(bool? value) {
    if (value == null) {
      return 'PENDING CHECK';
    }
    return value ? 'MATCH' : 'MISMATCH';
  }

  List<_TelemetryStatData> _overlayStats(
    AttestationRecord record,
    AttestationProofPayload proofPayload,
  ) {
    if (record.isFile) {
      return [
        _TelemetryStatData(label: 'TYPE', value: record.assetTypeLabel),
        _TelemetryStatData(
          label: 'MIME',
          value: record.mimeTypeLabel,
          highlight: true,
        ),
      ];
    }

    final cameraLabel = proofPayload.readStringAny(const ['cameraLabel']);
    final cameraDetails = proofPayload.readStringAny(const [
      'cameraDetailsLabel',
    ]);
    final buildLabel = proofPayload.readStringAny(const [
      'buildLabel',
      'appVersion',
    ]);

    return [
      _TelemetryStatData(label: 'CAM', value: cameraLabel ?? 'UNKNOWN'),
      _TelemetryStatData(
        label: 'DETAIL',
        value: cameraDetails ?? buildLabel ?? 'UNAVAILABLE',
        highlight: true,
      ),
    ];
  }

  String _geospatialValue(AttestationProofPayload proofPayload) {
    final gpsLabel = proofPayload.readStringAny(const [
      'gpsLabel',
      'gps',
      'locationLabel',
    ]);
    final altitudeLabel = proofPayload.readStringAny(const [
      'altitudeLabel',
      'altitude',
    ]);
    if (gpsLabel != null) {
      if (altitudeLabel == null) {
        return gpsLabel;
      }
      return '$gpsLabel // ALT $altitudeLabel';
    }

    final latitude = proofPayload.readNumberAny(const ['latitude', 'lat']);
    final longitude = proofPayload.readNumberAny(const [
      'longitude',
      'lng',
      'lon',
    ]);
    if (latitude != null && longitude != null) {
      final accuracy = proofPayload.readNumberAny(const [
        'accuracy',
        'gpsAccuracy',
      ]);
      final coordLabel =
          '${latitude.toStringAsFixed(5)}, ${longitude.toStringAsFixed(5)}';
      if (accuracy == null) {
        if (altitudeLabel == null) {
          return coordLabel;
        }
        return '$coordLabel // ALT $altitudeLabel';
      }
      final base = '$coordLabel (${accuracy.toStringAsFixed(0)}m)';
      if (altitudeLabel == null) {
        return base;
      }
      return '$base // ALT $altitudeLabel';
    }

    return 'Geospatial metadata unavailable for this capture.';
  }

  String? _geospatialAccent(AttestationProofPayload proofPayload) {
    final gpsLabel = proofPayload.readStringAny(const [
      'gpsLabel',
      'gps',
      'locationLabel',
    ]);
    if (gpsLabel == null) {
      return 'LOCK UNAVAILABLE';
    }
    if (gpsLabel.contains(', ')) {
      return 'GPS LOCK';
    }
    return null;
  }
}

class _TelemetryStatData {
  const _TelemetryStatData({
    required this.label,
    required this.value,
    this.highlight = false,
  });

  final String label;
  final String value;
  final bool highlight;
}

class _PreviewFramePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = _detailCorner
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;

    const inset = 18.0;
    const corner = 14.0;
    final corners = [
      (
        const Offset(inset, inset),
        const Offset(inset + corner, inset),
        const Offset(inset, inset + corner),
      ),
      (
        Offset(size.width - inset, inset),
        Offset(size.width - inset - corner, inset),
        Offset(size.width - inset, inset + corner),
      ),
      (
        Offset(inset, size.height - inset),
        Offset(inset + corner, size.height - inset),
        Offset(inset, size.height - inset - corner),
      ),
      (
        Offset(size.width - inset, size.height - inset),
        Offset(size.width - inset - corner, size.height - inset),
        Offset(size.width - inset, size.height - inset - corner),
      ),
    ];

    for (final cornerData in corners) {
      final path = Path()
        ..moveTo(cornerData.$1.dx, cornerData.$1.dy)
        ..lineTo(cornerData.$2.dx, cornerData.$2.dy)
        ..moveTo(cornerData.$1.dx, cornerData.$1.dy)
        ..lineTo(cornerData.$3.dx, cornerData.$3.dy);
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _OverlayStat extends StatelessWidget {
  const _OverlayStat({
    required this.label,
    required this.value,
    this.highlight = false,
  });

  final String label;
  final String value;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return RichText(
      text: TextSpan(
        children: [
          TextSpan(
            text: '$label ',
            style: AppTextStyles.labelLarge.copyWith(
              color: const Color(0xFFD0D3DE),
              letterSpacing: 0.8,
            ),
          ),
          TextSpan(
            text: value,
            style: AppTextStyles.labelLarge.copyWith(
              color: highlight ? AppColors.statusActive : Colors.white,
              letterSpacing: 0.8,
            ),
          ),
        ],
      ),
    );
  }
}

class _FilePreviewPlaceholder extends StatelessWidget {
  const _FilePreviewPlaceholder({required this.record});

  final AttestationRecord record;

  @override
  Widget build(BuildContext context) {
    final icon = record.mimeTypeLabel == 'application/pdf'
        ? Icons.picture_as_pdf_rounded
        : Icons.insert_drive_file_rounded;

    return Container(
      color: AppColors.surfaceElevated,
      alignment: Alignment.center,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 54, color: AppColors.primary),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              record.assetName,
              textAlign: TextAlign.center,
              style: AppTextStyles.bodyMedium.copyWith(
                color: AppColors.textPrimary,
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${record.formattedFileSize} // ${record.mimeTypeLabel}',
            textAlign: TextAlign.center,
            style: AppTextStyles.bodySmall.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailCell extends StatelessWidget {
  const _DetailCell({
    required this.label,
    required this.value,
    this.canCopy = false,
    this.copyValue,
    this.showDivider = true,
    this.accent,
  });

  final String label;
  final String value;
  final bool canCopy;
  final String? copyValue;
  final bool showDivider;
  final String? accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        border: showDivider
            ? Border(bottom: BorderSide(color: _detailPanelBorder))
            : null,
      ),
      padding: const EdgeInsets.fromLTRB(14, 18, 14, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  label,
                  style: AppTextStyles.labelSmall.copyWith(
                    color: _detailMutedText,
                    letterSpacing: 1.2,
                  ),
                ),
              ),
              if (accent != null)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text(
                    accent!,
                    style: AppTextStyles.labelSmall.copyWith(
                      color: AppColors.statusActive,
                      letterSpacing: 1,
                    ),
                  ),
                ),
              if (canCopy && copyValue != null)
                InkWell(
                  onTap: () async {
                    await Clipboard.setData(ClipboardData(text: copyValue!));
                    if (!context.mounted) {
                      return;
                    }
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(SnackBar(content: Text('$label copied')));
                  },
                  child: Padding(
                    padding: EdgeInsets.only(left: 8),
                    child: Icon(
                      Icons.content_copy_rounded,
                      size: 16,
                      color: _detailMutedText,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value,
            style: AppTextStyles.labelLarge.copyWith(
              color: AppColors.textPrimary,
              height: 1.55,
              letterSpacing: 0.3,
            ),
          ),
        ],
      ),
    );
  }
}
