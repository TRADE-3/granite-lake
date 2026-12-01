import 'dart:io';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../app.dart';
import '../../../core/router/app_router.dart';
import '../../../core/state/granite_lake_controller.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../trade3/widgets/restore_files_button.dart';

enum _VerificationFilter {
  any,
  anchored,
  pending,
  submissionFailed,
  verificationFailed,
  tamperDetected,
}

// submissionFailed: the transaction itself never made it on-chain
// (FAILED_SUBMISSION/FAILED_NOT_CONFIGURED) - a real, definite failure.
// verificationFailed: the transaction succeeded on-chain, but a later,
// separate check (verifyAttestationOnChain) found the on-chain event
// doesn't match what was expected locally - a materially different kind of
// problem (possible tampering/mismatch) from the submission ever failing.
// tamperDetected: offline-queue at-rest encryption (§7.3) - this row's own
// locally-stored data failed its integrity check on decrypt. The chain was
// never involved at all, which is what makes this different from either
// failure above.
enum _VerificationStatus {
  anchored,
  pending,
  submissionFailed,
  verificationFailed,
  tamperDetected,
}

enum _AssetTypeFilter { all, photos, files }

enum _PeriodFilter { allTime, today, last7Days, last30Days }

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  final TextEditingController _searchController = TextEditingController();
  final Set<String> _verificationRequested = <String>{};

  bool _isSearchVisible = false;
  String _searchQuery = '';
  String _selectedProject = 'All';
  _VerificationFilter _verificationFilter = _VerificationFilter.any;
  _AssetTypeFilter _assetTypeFilter = _AssetTypeFilter.all;
  _PeriodFilter _periodFilter = _PeriodFilter.allTime;
  bool _isUnlockingQueue = false;
  bool _isRetryingQueue = false;

  Future<void> _unlockPendingQueue() async {
    if (_isUnlockingQueue) {
      return;
    }
    setState(() => _isUnlockingQueue = true);
    // unlockQueueForSubmission() ensures a signing session, batch-decrypts
    // every queued row behind one biometric prompt, and triggers
    // retryPendingAttestations() itself (offline-capture design doc §7.3).
    await GraniteLakeScope.of(context).unlockQueueForSubmission();
    if (!mounted) {
      return;
    }
    setState(() => _isUnlockingQueue = false);
  }

  Future<void> _retryPendingQueue() async {
    if (_isRetryingQueue) {
      return;
    }
    setState(() => _isRetryingQueue = true);
    // Manual escape hatch for when the session is still active (so the
    // Unlock CTA below doesn't even show) but nothing has triggered a sweep
    // yet - background/foreground and connectivity-change triggers can lag
    // by up to their own poll interval.
    await GraniteLakeScope.of(context).retryPendingAttestations();
    if (!mounted) {
      return;
    }
    setState(() => _isRetryingQueue = false);
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = GraniteLakeScope.of(context);
    final captures = controller.ownAttestationHistory;
    final projectTitlesById = {
      for (final project in controller.projects)
        project.projectId: project.title,
    };
    final availableProjects = <String>{
      'All',
      ...captures.map((capture) => _projectLabel(capture, projectTitlesById)),
    }.toList()..sort();
    final filteredCaptures = captures
        .where((capture) => _matchesSearch(capture, projectTitlesById))
        .where((capture) => _matchesProject(capture, projectTitlesById))
        .where(_matchesAssetType)
        .where((capture) => _matchesVerification(capture, controller))
        .where(_matchesPeriod)
        .toList();
    final capturesToVerify = filteredCaptures
        .where(
          (capture) =>
              capture.isAttestationAnchored &&
              !_verificationRequested.contains(capture.captureId),
        )
        .toList();
    if (capturesToVerify.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        _verificationRequested.addAll(
          capturesToVerify.map((capture) => capture.captureId),
        );
        controller.verifyAttestationsOnChain(capturesToVerify);
      });
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'History',
                      style: AppTextStyles.displayMedium.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  _HeaderIconButton(
                    icon: Icons.devices_rounded,
                    tooltip: 'Other devices',
                    onTap: () => context.push(AppRoutes.otherDevices),
                  ),
                  const SizedBox(width: 8),
                  _HeaderIconButton(
                    icon: _isSearchVisible
                        ? Icons.close_rounded
                        : Icons.search_rounded,
                    onTap: _toggleSearch,
                  ),
                  const SizedBox(width: 8),
                  _HeaderIconButton(
                    icon: Icons.tune_rounded,
                    menuItems: [
                      const PopupMenuItem<String>(
                        value: 'clear',
                        child: Text('Clear filters'),
                      ),
                      PopupMenuItem<String>(
                        value: _isSearchVisible ? 'hide_search' : 'show_search',
                        child: Text(
                          _isSearchVisible ? 'Hide search' : 'Show search',
                        ),
                      ),
                    ],
                    onSelected: (value) {
                      if (value == 'clear') {
                        _clearFilters();
                      } else if (value == 'show_search' ||
                          value == 'hide_search') {
                        _toggleSearch();
                      }
                    },
                  ),
                ],
              ),
              if (controller.pendingAttestationCount > 0) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceElevated,
                    border: Border.all(color: AppColors.borderActive),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.cloud_upload_outlined,
                        size: 16,
                        color: AppColors.textSecondary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          controller.queueUnlockNeeded
                              ? '${controller.pendingAttestationCount} capture(s) queued - unlock to submit.'
                              : '${controller.pendingAttestationCount} capture(s) queued for submission.',
                          style: AppTextStyles.bodySmall.copyWith(
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                      if (controller.queueUnlockNeeded)
                        TextButton(
                          onPressed: _isUnlockingQueue
                              ? null
                              : _unlockPendingQueue,
                          child: Text(
                            _isUnlockingQueue ? 'UNLOCKING...' : 'UNLOCK',
                            style: AppTextStyles.labelMedium.copyWith(
                              color: AppColors.primary,
                            ),
                          ),
                        )
                      else
                        TextButton(
                          onPressed: _isRetryingQueue
                              ? null
                              : _retryPendingQueue,
                          child: Text(
                            _isRetryingQueue ? 'RETRYING...' : 'RETRY NOW',
                            style: AppTextStyles.labelMedium.copyWith(
                              color: AppColors.primary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              if (_isSearchVisible) ...[
                const SizedBox(height: 14),
                TextField(
                  controller: _searchController,
                  onChanged: (value) {
                    setState(() => _searchQuery = value.trim().toLowerCase());
                  },
                  style: AppTextStyles.bodyMedium.copyWith(
                    color: AppColors.textPrimary,
                  ),
                  decoration: InputDecoration(
                    hintText: 'Search project, note, tags, or hash',
                    hintStyle: AppTextStyles.bodyMedium.copyWith(
                      color: AppColors.textMuted,
                    ),
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      color: AppColors.textSecondary,
                    ),
                    suffixIcon: _searchQuery.isEmpty
                        ? null
                        : IconButton(
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _searchQuery = '');
                            },
                            icon: Icon(
                              Icons.close_rounded,
                              color: AppColors.textSecondary,
                            ),
                          ),
                    filled: true,
                    fillColor: AppColors.surface,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 14,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: AppColors.borderActive),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: AppColors.primary),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _MenuChip<String>(
                      label: 'Project: $_selectedProject',
                      isActive: _selectedProject != 'All',
                      value: _selectedProject,
                      items: availableProjects,
                      labelBuilder: (value) => value,
                      onSelected: (value) {
                        setState(() => _selectedProject = value);
                      },
                    ),
                    const SizedBox(width: 8),
                    _MenuChip<_VerificationFilter>(
                      label:
                          'Verification: ${_verificationLabel(_verificationFilter)}',
                      isActive: _verificationFilter != _VerificationFilter.any,
                      value: _verificationFilter,
                      items: _VerificationFilter.values,
                      labelBuilder: _verificationLabel,
                      onSelected: (value) {
                        setState(() => _verificationFilter = value);
                      },
                    ),
                    const SizedBox(width: 8),
                    _MenuChip<_AssetTypeFilter>(
                      label: 'Type: ${_assetTypeLabel(_assetTypeFilter)}',
                      isActive: _assetTypeFilter != _AssetTypeFilter.all,
                      value: _assetTypeFilter,
                      items: _AssetTypeFilter.values,
                      labelBuilder: _assetTypeLabel,
                      onSelected: (value) {
                        setState(() => _assetTypeFilter = value);
                      },
                    ),
                    const SizedBox(width: 8),
                    _MenuChip<_PeriodFilter>(
                      label: 'Period: ${_periodLabel(_periodFilter)}',
                      isActive: _periodFilter != _PeriodFilter.allTime,
                      value: _periodFilter,
                      items: _PeriodFilter.values,
                      labelBuilder: _periodLabel,
                      onSelected: (value) {
                        setState(() => _periodFilter = value);
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        if (controller.canRestoreFiles)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: RestoreFilesButton(),
          ),
        Expanded(
          child: filteredCaptures.isEmpty
              ? _EmptyHistoryState(hasFilters: _hasActiveFilters)
              : ListView.separated(
                  padding: const EdgeInsets.only(bottom: 20),
                  itemCount: filteredCaptures.length,
                  separatorBuilder: (context, index) =>
                      Divider(height: 1, color: AppColors.border),
                  itemBuilder: (context, index) {
                    final capture = filteredCaptures[index];
                    return _HistoryRow(
                      capture: capture,
                      projectLabel: _projectLabel(capture, projectTitlesById),
                      verification: controller.attestationVerificationFor(
                        capture.captureId,
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  bool get _hasActiveFilters =>
      _searchQuery.isNotEmpty ||
      _selectedProject != 'All' ||
      _verificationFilter != _VerificationFilter.any ||
      _assetTypeFilter != _AssetTypeFilter.all ||
      _periodFilter != _PeriodFilter.allTime;

  void _toggleSearch() {
    setState(() {
      if (_isSearchVisible) {
        _searchController.clear();
        _searchQuery = '';
      }
      _isSearchVisible = !_isSearchVisible;
    });
  }

  bool _matchesSearch(
    AttestationRecord capture,
    Map<String, String> projectTitlesById,
  ) {
    if (_searchQuery.isEmpty) {
      return true;
    }

    final haystack = [
      _projectLabel(capture, projectTitlesById),
      capture.displayTitle,
      capture.assetName,
      capture.assetTypeLabel,
      capture.mimeTypeLabel,
      capture.imageSha256,
      capture.shortHash,
      ...capture.tags,
    ].join(' ').toLowerCase();

    return haystack.contains(_searchQuery);
  }

  bool _matchesProject(
    AttestationRecord capture,
    Map<String, String> projectTitlesById,
  ) {
    if (_selectedProject == 'All') {
      return true;
    }
    return _projectLabel(capture, projectTitlesById) == _selectedProject;
  }

  String _projectLabel(
    AttestationRecord capture,
    Map<String, String> projectTitlesById,
  ) {
    final projectId = capture.projectId?.trim();
    if (projectId == null || projectId.isEmpty) {
      return 'UNASSIGNED';
    }

    final title = projectTitlesById[projectId]?.trim();
    if (title != null && title.isNotEmpty) {
      return title;
    }

    return projectId;
  }

  bool _matchesVerification(
    AttestationRecord capture,
    GraniteLakeController controller,
  ) {
    final status = _verificationStatusFor(
      capture,
      controller.attestationVerificationFor(capture.captureId),
    );
    switch (_verificationFilter) {
      case _VerificationFilter.any:
        return true;
      case _VerificationFilter.anchored:
        return status == _VerificationStatus.anchored;
      case _VerificationFilter.pending:
        return status == _VerificationStatus.pending;
      case _VerificationFilter.submissionFailed:
        return status == _VerificationStatus.submissionFailed;
      case _VerificationFilter.verificationFailed:
        return status == _VerificationStatus.verificationFailed;
      case _VerificationFilter.tamperDetected:
        return status == _VerificationStatus.tamperDetected;
    }
  }

  bool _matchesAssetType(AttestationRecord capture) {
    return switch (_assetTypeFilter) {
      _AssetTypeFilter.all => true,
      _AssetTypeFilter.photos => capture.isPhoto,
      _AssetTypeFilter.files => capture.isFile,
    };
  }

  bool _matchesPeriod(AttestationRecord capture) {
    final capturedAt = capture.capturedAt.toLocal();
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);

    switch (_periodFilter) {
      case _PeriodFilter.allTime:
        return true;
      case _PeriodFilter.today:
        return !capturedAt.isBefore(todayStart);
      case _PeriodFilter.last7Days:
        return !capturedAt.isBefore(now.subtract(const Duration(days: 7)));
      case _PeriodFilter.last30Days:
        return !capturedAt.isBefore(now.subtract(const Duration(days: 30)));
    }
  }

  void _clearFilters() {
    setState(() {
      _selectedProject = 'All';
      _verificationFilter = _VerificationFilter.any;
      _assetTypeFilter = _AssetTypeFilter.all;
      _periodFilter = _PeriodFilter.allTime;
      _searchController.clear();
      _searchQuery = '';
      _isSearchVisible = false;
    });
  }

  static String _verificationLabel(_VerificationFilter filter) {
    return switch (filter) {
      _VerificationFilter.any => 'Any',
      _VerificationFilter.anchored => 'Confirmed',
      _VerificationFilter.pending => 'Pending',
      _VerificationFilter.submissionFailed => 'Submission Failed',
      _VerificationFilter.verificationFailed => 'Verification Failed',
      _VerificationFilter.tamperDetected => 'Tamper Detected',
    };
  }

  static String _periodLabel(_PeriodFilter filter) {
    return switch (filter) {
      _PeriodFilter.allTime => 'All Time',
      _PeriodFilter.today => 'Today',
      _PeriodFilter.last7Days => 'Last 7D',
      _PeriodFilter.last30Days => 'Last 30D',
    };
  }

  static String _assetTypeLabel(_AssetTypeFilter filter) {
    return switch (filter) {
      _AssetTypeFilter.all => 'All',
      _AssetTypeFilter.photos => 'Photos',
      _AssetTypeFilter.files => 'Files',
    };
  }

  static _VerificationStatus _verificationStatusFor(
    AttestationRecord capture,
    AttestationChainVerificationRecord? verification,
  ) {
    // Submission status (did the transaction actually land on-chain) and
    // verification status (has a live check since confirmed it) are two
    // different things - the transaction's own success is ground truth and
    // takes priority. Every anchored record starts with a local "pending"
    // verification placeholder (see GraniteLakeController._localVerification)
    // until a live check resolves it; without connectivity that check can
    // never run, which previously showed an already-anchored capture as
    // PENDING indefinitely. Only a verification that actually resolved to a
    // genuine mismatch/failure should downgrade an anchored capture - never
    // the mere absence of a completed check.
    if (capture.isAttestationAnchored) {
      if (verification != null &&
          !verification.isVerified &&
          !verification.isPending) {
        // The transaction landed on-chain fine - this is a mismatch found
        // by a later, separate check, not a submission problem.
        return _VerificationStatus.verificationFailed;
      }
      return _VerificationStatus.anchored;
    }
    if (capture.isAttestationPending) {
      return _VerificationStatus.pending;
    }
    if (capture.isTamperDetected) {
      return _VerificationStatus.tamperDetected;
    }
    // Not anchored and not pending: the transaction itself never made it
    // on-chain (FAILED_SUBMISSION/FAILED_NOT_CONFIGURED).
    return _VerificationStatus.submissionFailed;
  }
}

class _HeaderIconButton extends StatelessWidget {
  const _HeaderIconButton({
    required this.icon,
    this.onTap,
    this.menuItems,
    this.onSelected,
    this.tooltip,
  });

  final IconData icon;
  final String? tooltip;
  final VoidCallback? onTap;
  final List<PopupMenuEntry<String>>? menuItems;
  final ValueChanged<String>? onSelected;

  @override
  Widget build(BuildContext context) {
    final button = Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.borderActive),
        color: AppColors.surface,
      ),
      child: Icon(icon, size: 18, color: AppColors.textSecondary),
    );

    if (menuItems != null && onSelected != null) {
      return PopupMenuButton<String>(
        onSelected: onSelected,
        color: AppColors.surfaceElevated,
        itemBuilder: (context) => menuItems!,
        child: button,
      );
    }

    final tappable = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: button,
    );
    final label = tooltip;
    return label == null ? tappable : Tooltip(message: label, child: tappable);
  }
}

class _MenuChip<T> extends StatelessWidget {
  const _MenuChip({
    required this.label,
    required this.items,
    required this.value,
    required this.labelBuilder,
    required this.onSelected,
    this.isActive = false,
  });

  final String label;
  final List<T> items;
  final T value;
  final String Function(T value) labelBuilder;
  final ValueChanged<T> onSelected;
  final bool isActive;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<T>(
      onSelected: onSelected,
      color: AppColors.surfaceElevated,
      itemBuilder: (context) => items
          .map(
            (item) => PopupMenuItem<T>(
              value: item,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      labelBuilder(item),
                      style: AppTextStyles.bodyMedium.copyWith(
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  if (item == value)
                    Icon(Icons.check_rounded, color: AppColors.primary),
                ],
              ),
            ),
          )
          .toList(),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: isActive ? AppColors.primary.withAlpha(18) : AppColors.surface,
          border: Border.all(
            color: isActive ? AppColors.primary : AppColors.borderActive,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label.toUpperCase(),
              style: AppTextStyles.labelMedium.copyWith(
                color: isActive ? AppColors.primary : AppColors.textSecondary,
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.arrow_drop_down_rounded,
              size: 18,
              color: isActive ? AppColors.primary : AppColors.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyHistoryState extends StatelessWidget {
  const _EmptyHistoryState({required this.hasFilters});

  final bool hasFilters;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.history_rounded, size: 48, color: AppColors.textMuted),
            const SizedBox(height: 16),
            Text(
              hasFilters ? 'NO MATCHING ASSETS' : 'NO ASSETS YET',
              style: AppTextStyles.labelMedium.copyWith(
                color: AppColors.textMuted,
                letterSpacing: 1.0,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              hasFilters
                  ? 'Try adjusting search, project, verification, or period filters.'
                  : 'Start a secure session and capture a photo or file to build your on-device records.',
              textAlign: TextAlign.center,
              style: AppTextStyles.bodySmall.copyWith(
                color: AppColors.textMuted,
                height: 1.6,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    required this.capture,
    required this.projectLabel,
    required this.verification,
  });

  final AttestationRecord capture;
  final String projectLabel;
  final AttestationChainVerificationRecord? verification;

  @override
  Widget build(BuildContext context) {
    final imageFile = File(capture.imagePath);
    final hasImage = capture.hasVisualPreview && imageFile.existsSync();
    final verificationStatus = _HistoryScreenState._verificationStatusFor(
      capture,
      verification,
    );

    return InkWell(
      onTap: () {
        context.push(AppRoutes.historyDetail, extra: capture);
      },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 64,
              height: 64,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: AppColors.surfaceElevated,
                border: Border.all(color: AppColors.borderActive),
              ),
              child: hasImage
                  ? Image.file(
                      imageFile,
                      fit: BoxFit.cover,
                      errorBuilder: (context, error, stackTrace) =>
                          _MissingThumb(capture: capture),
                    )
                  : _MissingThumb(capture: capture),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    projectLabel.toUpperCase(),
                    style: AppTextStyles.labelMedium.copyWith(
                      color: AppColors.primary,
                      letterSpacing: 0.4,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    capture.isFile
                        ? capture.assetName
                        : 'File Hash: ${capture.shortHash}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.bodyMedium.copyWith(
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    capture.isFile
                        ? 'File Hash: ${capture.shortHash}'
                        : capture.assetTypeLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.bodySmall.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  if (capture.tags.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      capture.tags.join(' • '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.labelSmall.copyWith(
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                _VerificationBadge(status: verificationStatus),
                if (capture.isRestored) ...[
                  const SizedBox(height: 4),
                  Text(
                    'RESTORED',
                    style: AppTextStyles.labelSmall.copyWith(
                      color: AppColors.statusEncrypt,
                    ),
                  ),
                ],
                const SizedBox(height: 6),
                Text(
                  _formatTimestamp(capture.capturedAt),
                  style: AppTextStyles.labelSmall.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _formatTimestamp(DateTime timestampUtc) {
    final local = timestampUtc.toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final date = DateTime(local.year, local.month, local.day);

    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    final ss = local.second.toString().padLeft(2, '0');

    if (date == today) {
      return '$hh:$mm:$ss';
    }

    if (date == today.subtract(const Duration(days: 1))) {
      return 'Yesterday';
    }

    return '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
  }
}

class _VerificationBadge extends StatelessWidget {
  const _VerificationBadge({required this.status});

  final _VerificationStatus status;

  @override
  Widget build(BuildContext context) {
    final (label, background, border, foreground) = switch (status) {
      _VerificationStatus.anchored => (
        'CONFIRMED',
        AppColors.statusActive.withAlpha(18),
        AppColors.statusActive.withAlpha(70),
        AppColors.statusActive,
      ),
      _VerificationStatus.pending => (
        'PENDING',
        AppColors.primary.withAlpha(20),
        AppColors.primary.withAlpha(70),
        AppColors.primary,
      ),
      _VerificationStatus.submissionFailed => (
        'SUBMIT FAILED',
        AppColors.statusError.withAlpha(18),
        AppColors.statusError.withAlpha(70),
        AppColors.statusError,
      ),
      _VerificationStatus.verificationFailed => (
        'MISMATCH',
        AppColors.statusError.withAlpha(18),
        AppColors.statusError.withAlpha(70),
        AppColors.statusError,
      ),
      _VerificationStatus.tamperDetected => (
        'TAMPER DETECTED',
        AppColors.statusError.withAlpha(18),
        AppColors.statusError.withAlpha(70),
        AppColors.statusError,
      ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        border: Border.all(color: border),
      ),
      child: Text(
        label,
        style: AppTextStyles.labelSmall.copyWith(
          color: foreground,
          letterSpacing: 1,
        ),
      ),
    );
  }
}

class _MissingThumb extends StatelessWidget {
  const _MissingThumb({required this.capture});

  final AttestationRecord capture;

  @override
  Widget build(BuildContext context) {
    final icon = capture.isFile
        ? capture.mimeTypeLabel == 'application/pdf'
              ? Icons.picture_as_pdf_rounded
              : Icons.insert_drive_file_rounded
        : Icons.image_not_supported_outlined;
    return Container(
      color: AppColors.surfaceElevated,
      child: Center(child: Icon(icon, color: AppColors.textMuted, size: 20)),
    );
  }
}
