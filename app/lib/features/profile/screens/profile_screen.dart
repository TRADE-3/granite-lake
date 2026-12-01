import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/router/app_router.dart';
import '../../../core/state/granite_lake_controller.dart';
import '../../../core/utils/sync_time_format.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text_styles.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  bool _isDeletingAccount = false;
  bool _isUnlinkingTrade3 = false;

  @override
  void initState() {
    super.initState();
    // Deferred to a microtask: GraniteLakeScope.of(context) is an
    // inherited-widget lookup that Flutter forbids calling synchronously
    // before initState() returns.
    unawaited(Future.microtask(_refreshWalletBalance));
  }

  Future<void> _refreshWalletBalance() async {
    if (!mounted) {
      return;
    }
    await GraniteLakeScope.of(context).refreshWalletSuiBalance();
  }

  @override
  Widget build(BuildContext context) {
    final controller = GraniteLakeScope.of(context);
    final employee = controller.employee;
    final identity = controller.identity;
    final binding = controller.biometricBinding;
    final deviceRegistration = controller.deviceRegistration;
    final session = controller.session;
    final isSessionActive = controller.hasActiveSession;
    final employeeId = employee?.employeeId ?? _employeeId(identity);
    final createdAt = identity == null
        ? 'Pending provisioning'
        : _formatDateTime(identity.createdAt);
    final boundAt = binding == null
        ? 'Not bound to this device'
        : _formatDateTime(binding.boundAt);
    final deviceModel =
        deviceRegistration?.displayModel ?? 'Device model unavailable';
    final platformLabel =
        deviceRegistration?.platformLabel ?? 'Awaiting device registration';
    final registeredDeviceAt = deviceRegistration == null
        ? 'Pending registration'
        : _formatDateTime(deviceRegistration.registeredAt);
    final tenantName = employee?.tenantName ?? _tenantName;
    final userEmail = (employee?.email.isNotEmpty ?? false)
        ? employee!.email
        : controller.photoAttestationClaim?.userEmail ?? '';
    final trade3Details = _trade3Details(employee);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'PROFILE & IDENTITY BINDING',
            style: AppTextStyles.labelMedium.copyWith(
              color: AppColors.textMuted,
              letterSpacing: 1.0,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Profile',
            style: AppTextStyles.displayMedium.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 20),
          _ProfileHeaderCard(
            isVerified: identity != null && binding != null,
            employeeId: employeeId,
            email: userEmail.isEmpty ? 'Not available' : userEmail,
            tenantName: tenantName,
            sponsorStatus: controller.isAttestationGasSponsored
                ? 'Fees covered by tenant'
                : 'Not sponsored',
            walletAddress: identity?.walletAddress ?? 'Secure ID not ready',
          ),
          // The tenant pays network fees for sponsored domains, so the
          // wallet balance and top-up steps don't apply.
          if (!controller.isAttestationGasSponsored) ...[
            const SizedBox(height: 22),
            const _SectionLabel('Account Balance'),
            const SizedBox(height: 10),
            _Panel(
              child: _WalletBalanceTile(
                suiBalance: controller.walletSuiBalanceSui,
                isRefreshing: controller.isRefreshingWalletSuiBalance,
                hasEnoughForAttestation: controller.hasEnoughSuiForAttestation,
                hasWallet: identity != null,
                walletAddress: identity?.walletAddress ?? '',
                onRefresh: () =>
                    controller.refreshWalletSuiBalance(force: true),
              ),
            ),
          ],
          if (trade3Details.isNotEmpty) ...[
            const SizedBox(height: 22),
            const _SectionLabel('Trade3 Profile'),
            const SizedBox(height: 10),
            _Panel(child: _KeyValueGrid(items: trade3Details)),
          ],
          const SizedBox(height: 22),
          const _SectionLabel('Session Protocol'),
          const SizedBox(height: 10),
          _Panel(
            child: Column(
              children: [
                _ProtocolTile(
                  icon: Icons.timer_outlined,
                  title: 'Session Limit',
                  subtitle: isSessionActive
                      ? '${_formatRemainingSession(controller.remainingSessionDuration)} remaining before secure lock'
                      : '${AppConstants.captureSessionDurationMinutes}m inactivity timeout',
                ),
                Divider(height: 1, color: AppColors.border),
                _ProtocolTile(
                  icon: Icons.lock_clock_outlined,
                  title: 'Auto-Lock',
                  subtitle: isSessionActive
                      ? 'Secure session expires at ${_formatTime(session?.expiresAt)}'
                      : 'Biometric unlock required to reactivate capture',
                  trailing: _StatusPill(
                    label: isSessionActive ? 'ENFORCED' : 'IDLE',
                    color: isSessionActive
                        ? AppColors.statusEncrypt
                        : AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          const _SectionLabel('Trade3 Account'),
          const SizedBox(height: 10),
          _Panel(
            child: _Trade3AccountTile(
              isPaired: controller.isTrade3Paired,
              isWorking: _isUnlinkingTrade3,
              lastSyncedAt: controller.trade3HierarchySyncedAt,
              onLink: () => GoRouter.of(context).push(AppRoutes.pair),
              onUnlink: () => _confirmUnlinkTrade3(controller),
            ),
          ),
          const SizedBox(height: 22),
          const _SectionLabel('Appearance'),
          const SizedBox(height: 10),
          _Panel(
            child: _ThemePreferenceTile(
              isDarkMode: controller.isDarkMode,
              onToggle: controller.toggleTheme,
            ),
          ),
          const SizedBox(height: 22),
          const _SectionLabel('Recovery Key'),
          const SizedBox(height: 10),
          _Panel(
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.key_rounded, color: AppColors.statusEncrypt),
              title: const Text('Save your recovery key'),
              subtitle: const Text('Needed to get back in after a reinstall'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => GoRouter.of(context).push(AppRoutes.recoveryKey),
            ),
          ),
          const SizedBox(height: 22),
          const _SectionLabel('Device Security'),
          const SizedBox(height: 10),
          _Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        color: AppColors.statusActive.withAlpha(18),
                      ),
                      child: Icon(
                        Icons.smartphone_rounded,
                        color: AppColors.statusActive,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Device Model',
                            style: AppTextStyles.bodyLarge.copyWith(
                              color: AppColors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            deviceModel,
                            style: AppTextStyles.labelLarge.copyWith(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    _StatusPill(
                      label: binding != null ? 'PROTECTED' : 'PENDING',
                      color: binding != null
                          ? AppColors.statusActive
                          : AppColors.textSecondary,
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Divider(height: 1, color: AppColors.border),
                const SizedBox(height: 16),
                _KeyValueGrid(
                  items: [
                    _KeyValueItem(label: 'Identity Created', value: createdAt),
                    _KeyValueItem(label: 'Biometric Bound', value: boundAt),
                    _KeyValueItem(label: 'Device OS', value: platformLabel),
                    _KeyValueItem(
                      label: 'Registered On',
                      value: registeredDeviceAt,
                    ),
                    _KeyValueItem(
                      label: 'Projects',
                      value: controller.isTrade3Paired
                          ? (controller.selectedTrade3Target?.displayLabel ??
                                'No payment schedule selected')
                          : controller.localProjects.isEmpty
                          ? 'No linked projects'
                          : '${controller.localProjects.length} assigned',
                    ),
                    _KeyValueItem(
                      label: 'Capture History',
                      value: controller.attestationHistory.isEmpty
                          ? 'No verified captures'
                          : '${controller.attestationHistory.length} records stored',
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 28),
          _DangerZoneCard(
            isDeleting: _isDeletingAccount,
            pendingCount: controller.pendingAttestationCount,
            onDelete: () => _confirmDeleteAccount(controller),
          ),
          const SizedBox(height: 14),
          Center(
            child: Text(
              _buildLabel,
              textAlign: TextAlign.center,
              style: AppTextStyles.hudValue.copyWith(
                color: AppColors.textMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Rows with no value (an account that never linked Trade3) are left out.
  List<_KeyValueItem> _trade3Details(EmployeeRecord? employee) {
    if (employee == null || employee.trade3UserId.isEmpty) {
      return const [];
    }
    final role = employee.role.replaceAll('_', ' ').toLowerCase();
    return [
      for (final (label, value) in [
        ('Name', employee.fullName),
        ('Email', employee.email),
        ('User ID', employee.trade3UserId),
        ('Company', employee.companyName),
        ('Role', role.isEmpty ? '' : role[0].toUpperCase() + role.substring(1)),
        ('Position', employee.position),
      ])
        if (value.isNotEmpty) _KeyValueItem(label: label, value: value),
    ];
  }

  Future<void> _confirmDeleteAccount(GraniteLakeController controller) async {
    // Defensive re-check: the button itself is disabled while any
    // submission is pending (see _DangerZoneCard), but this guards the
    // actual deletion regardless of how it's triggered - resetApplicationState
    // wipes local capture history unconditionally, and a pending row is
    // evidence that was captured but never actually anchored on-chain yet,
    // so it must never be silently discarded.
    if (controller.pendingAttestationCount > 0) {
      return;
    }

    final pendingUploads = controller.pendingTrade3UploadCount;
    final shouldDelete = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          backgroundColor: AppColors.surfaceElevated,
          title: Row(
            children: [
              Icon(Icons.warning_rounded, color: AppColors.statusError),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Delete your Trade3 Mobile account?',
                  style: AppTextStyles.headlineMedium,
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (text, isKey) in [
                  (
                    'This permanently deletes your Trade3 Mobile account and the app data on this phone.',
                    false,
                  ),
                  if (pendingUploads > 0)
                    (
                      pendingUploads == 1
                          ? '1 file is not yet uploaded to Trade3 and will be lost.'
                          : '$pendingUploads files are not yet uploaded to Trade3 and will be lost.',
                      true,
                    ),
                  (
                    'Your other phones will be signed out, but files stored on them stay there. To remove those, uninstall the app or clear its data on each phone.',
                    false,
                  ),
                  (
                    'Your data on the Trade3 website is safe and is not affected.',
                    true,
                  ),
                  (
                    controller.isAttestationGasSponsored
                        ? 'Records already written to the blockchain are permanent and can\'t be deleted. You can create a new account at any time.'
                        : 'Records already written to the blockchain are permanent and can\'t be deleted. Save your recovery key first if your wallet still holds SUI. You can create a new account at any time.',
                    false,
                  ),
                ])
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      text,
                      style: AppTextStyles.bodyMedium.copyWith(
                        color: isKey
                            ? AppColors.textPrimary
                            : AppColors.textSecondary,
                        fontWeight: isKey ? FontWeight.w700 : null,
                        height: 1.5,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(
                'CANCEL',
                style: AppTextStyles.buttonText.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(
                'DELETE',
                style: AppTextStyles.buttonText.copyWith(
                  color: AppColors.statusError,
                ),
              ),
            ),
          ],
        );
      },
    );

    if (shouldDelete != true || !mounted) {
      return;
    }

    setState(() => _isDeletingAccount = true);
    final result = await controller.deleteAccount();
    if (!mounted) {
      return;
    }
    setState(() => _isDeletingAccount = false);
    if (!result.isSuccess) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(result.message ?? 'Could not delete your account.'),
          ),
        );
      return;
    }
    GoRouter.of(context).go(AppRoutes.welcome);
  }

  Future<void> _confirmUnlinkTrade3(GraniteLakeController controller) async {
    final shouldUnlink = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          backgroundColor: AppColors.surfaceElevated,
          title: Row(
            children: [
              Icon(Icons.logout_rounded, color: AppColors.textWarning),
              const SizedBox(width: 10),
              const Expanded(child: Text('Log out?')),
            ],
          ),
          content: Text(
            'This logs out this phone only. You cannot capture or verify anything '
            'until you scan a new Trade3 QR code. Your history and files stay '
            'on this phone.',
            style: AppTextStyles.bodyMedium.copyWith(
              color: AppColors.textSecondary,
              height: 1.5,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(
                'CANCEL',
                style: AppTextStyles.buttonText.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(
                'LOG OUT',
                style: AppTextStyles.buttonText.copyWith(
                  color: AppColors.textWarning,
                ),
              ),
            ),
          ],
        );
      },
    );

    if (shouldUnlink != true || !mounted) {
      return;
    }

    setState(() => _isUnlinkingTrade3 = true);
    final result = await controller.disconnectTrade3();
    if (!mounted) {
      return;
    }
    setState(() => _isUnlinkingTrade3 = false);
    if (!result.isSuccess) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(result.message ?? 'Could not log you out.')),
        );
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Logged out')));
  }
}

/// EP-05 unlink entry point: the linked/not-linked state of this device's
/// Trade3 pairing, plus the unlink action. Pairing entry lives here (when
/// unlinked) and in the Projects tab.
class _Trade3AccountTile extends StatelessWidget {
  const _Trade3AccountTile({
    required this.isPaired,
    required this.isWorking,
    required this.lastSyncedAt,
    required this.onLink,
    required this.onUnlink,
  });

  final bool isPaired;
  final bool isWorking;
  final DateTime? lastSyncedAt;
  final VoidCallback onLink;
  final VoidCallback onUnlink;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: (isPaired ? AppColors.statusActive : AppColors.textMuted)
                  .withAlpha(24),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              isPaired ? Icons.link_rounded : Icons.link_off_rounded,
              color: isPaired ? AppColors.statusActive : AppColors.textMuted,
              size: 22,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isPaired ? 'Account linked' : 'Not linked',
                  style: AppTextStyles.headlineMedium.copyWith(fontSize: 18),
                ),
                const SizedBox(height: 4),
                Text(
                  isPaired
                      ? 'Projects synced${lastSyncedAt == null ? '' : ' ${formatSyncStamp(lastSyncedAt!)}'}'
                      : 'Link to see your Trade3 projects',
                  style: AppTextStyles.labelLarge.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          isWorking
              ? const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : isPaired
              ? OutlinedButton(
                  onPressed: onUnlink,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.textWarning,
                    // The app-wide outlined button theme is full-width
                    // (minimumSize width: infinity), which inside this Row
                    // starves the text column to ~0 width. Size to content.
                    minimumSize: const Size(0, 40),
                    // Equal sides keep the icon and label centred.
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    side: BorderSide(
                      color: AppColors.textWarning.withAlpha(90),
                    ),
                    visualDensity: VisualDensity.compact,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.logout_rounded, size: 16),
                      const SizedBox(width: 6),
                      Text(
                        'LOG OUT',
                        style: AppTextStyles.buttonText.copyWith(
                          fontSize: 12,
                          letterSpacing: 0.4,
                          color: AppColors.textWarning,
                        ),
                      ),
                    ],
                  ),
                )
              : FilledButton.tonalIcon(
                  onPressed: onLink,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 40),
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.link_rounded, size: 16),
                  label: Text('LINK', style: AppTextStyles.buttonText),
                ),
        ],
      ),
    );
  }
}

/// A "danger zone" treatment for account deletion - set apart from the rest
/// of the profile with its own tinted card, warning header, and filled
/// (rather than plain outlined) button, so the destructive action reads with
/// appropriate visual weight instead of blending in as just another row.
/// Also the one place that enforces "no pending submissions" - blocking the
/// button and explaining why, rather than letting the crew tap it and get an
/// unexplained rejection.
class _DangerZoneCard extends StatelessWidget {
  const _DangerZoneCard({
    required this.isDeleting,
    required this.pendingCount,
    required this.onDelete,
  });

  final bool isDeleting;
  final int pendingCount;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final isBlocked = pendingCount > 0;
    final contentColor = (isDeleting || isBlocked)
        ? AppColors.textMuted
        : AppColors.actionText;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.statusError.withAlpha(16),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.statusError.withAlpha(70)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: AppColors.statusError.withAlpha(28),
                ),
                child: Icon(
                  Icons.warning_rounded,
                  size: 18,
                  color: AppColors.statusError,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                'DANGER ZONE',
                style: AppTextStyles.labelMedium.copyWith(
                  color: AppColors.statusError,
                  letterSpacing: 1.4,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            'Permanently deletes your Trade3 Mobile account and the app data on this phone. This cannot be undone.',
            style: AppTextStyles.bodySmall.copyWith(
              color: AppColors.textSecondary,
              height: 1.5,
            ),
          ),
          if (isBlocked) ...[
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.surfaceElevated,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.borderActive),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.hourglass_top_rounded,
                    size: 16,
                    color: AppColors.textWarning,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      pendingCount == 1
                          ? '1 capture is still pending submission. Submit or resolve it before deleting your account, so it isn\'t lost.'
                          : '$pendingCount captures are still pending submission. Submit or resolve them before deleting your account, so they aren\'t lost.',
                      style: AppTextStyles.bodySmall.copyWith(
                        color: AppColors.textWarning,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: (isDeleting || isBlocked) ? null : onDelete,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.statusError,
                disabledBackgroundColor: AppColors.statusError.withAlpha(40),
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                elevation: 0,
              ),
              icon: isDeleting
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: contentColor,
                      ),
                    )
                  : Icon(
                      isBlocked
                          ? Icons.lock_outline_rounded
                          : Icons.delete_forever_rounded,
                      color: contentColor,
                    ),
              label: Text(
                isDeleting
                    ? 'DELETING ACCOUNT'
                    : isBlocked
                    ? 'RESOLVE PENDING SUBMISSIONS FIRST'
                    : 'DELETE ACCOUNT',
                style: AppTextStyles.buttonText.copyWith(color: contentColor),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ProfileHeaderCard extends StatelessWidget {
  const _ProfileHeaderCard({
    required this.isVerified,
    required this.employeeId,
    required this.email,
    required this.tenantName,
    required this.sponsorStatus,
    required this.walletAddress,
  });

  final bool isVerified;
  final String employeeId;
  final String email;
  final String tenantName;
  final String sponsorStatus;
  final String walletAddress;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: AppColors.primary.withAlpha(24),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'TRADE3',
                    style: AppTextStyles.labelLarge.copyWith(
                      color: AppColors.textPrimary,
                      letterSpacing: 1.5,
                    ),
                  ),
                ),
                Icon(
                  isVerified
                      ? Icons.verified_rounded
                      : Icons.gpp_maybe_outlined,
                  color: const Color(0xFFC5D0FF),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: AppColors.border),
          Container(
            width: double.infinity,
            margin: const EdgeInsets.all(16),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.surfaceElevated,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.borderActive),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _KeyValueGrid(
                  items: [
                    _KeyValueItem(label: 'Employee ID', value: employeeId),
                    _KeyValueItem(label: 'Tenant', value: tenantName),
                    _KeyValueItem(
                      label: 'Sponsor Status',
                      value: sponsorStatus,
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                _DataBlock(label: 'Email', value: email),
                const SizedBox(height: 14),
                _DataBlock(
                  label: 'Secure ID',
                  value: walletAddress,
                  canCopy: walletAddress != 'Secure ID not ready',
                  copyValue: walletAddress != 'Secure ID not ready'
                      ? walletAddress
                      : null,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _WalletBalanceTile extends StatelessWidget {
  const _WalletBalanceTile({
    required this.suiBalance,
    required this.isRefreshing,
    required this.hasEnoughForAttestation,
    required this.hasWallet,
    required this.walletAddress,
    required this.onRefresh,
  });

  final String walletAddress;
  final double? suiBalance;
  final bool isRefreshing;
  final bool hasEnoughForAttestation;
  final bool hasWallet;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final showLowBalanceWarning =
        hasWallet && suiBalance != null && !hasEnoughForAttestation;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: AppColors.statusActive.withAlpha(18),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                Icons.account_balance_wallet_outlined,
                color: AppColors.statusActive,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Balance',
                    style: AppTextStyles.headlineMedium.copyWith(fontSize: 18),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    hasWallet
                        ? _formatSuiBalance(suiBalance)
                        : 'Secure ID not ready',
                    style: AppTextStyles.labelLarge.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            if (isRefreshing)
              const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              IconButton(
                onPressed: hasWallet ? onRefresh : null,
                icon: const Icon(Icons.refresh_rounded),
                color: AppColors.textSecondary,
                tooltip: 'Refresh balance',
                visualDensity: VisualDensity.compact,
              ),
          ],
        ),
        if (hasWallet) ...[
          const SizedBox(height: 14),
          Divider(height: 1, color: AppColors.border),
          const SizedBox(height: 14),
          Text(
            'HOW TO TOP UP',
            style: AppTextStyles.labelSmall.copyWith(
              color: AppColors.textMuted,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(height: 10),
          const _TopUpStep(
            number: '1',
            text: 'Copy your secure ID using the button below.',
          ),
          const _TopUpStep(
            number: '2',
            text: 'Open the top-up page and paste your secure ID.',
          ),
          const _TopUpStep(
            number: '3',
            text: 'Come back here and tap refresh to see your new balance.',
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () =>
                      _copyValue(context, 'Secure ID', walletAddress),
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text('Copy secure ID'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: () => launchUrl(
                    Uri.parse(AppConstants.topUpUrl),
                    mode: LaunchMode.externalApplication,
                  ),
                  icon: const Icon(Icons.open_in_new_rounded, size: 16),
                  label: const Text('Top-up account'),
                ),
              ),
            ],
          ),
        ],
        if (showLowBalanceWarning) ...[
          const SizedBox(height: 16),
          Divider(height: 1, color: AppColors.border),
          const SizedBox(height: 16),
          Row(
            children: [
              const Icon(
                Icons.warning_amber_rounded,
                color: Color(0xFFFFB347),
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Balance is too low to submit new captures for verification.',
                  style: AppTextStyles.labelLarge.copyWith(
                    color: const Color(0xFFFFB347),
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _TopUpStep extends StatelessWidget {
  const _TopUpStep({required this.number, required this.text});

  final String number;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 20,
            height: 20,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.primary.withAlpha(24),
              shape: BoxShape.circle,
            ),
            child: Text(
              number,
              style: AppTextStyles.labelSmall.copyWith(
                color: AppColors.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: AppTextStyles.bodySmall.copyWith(
                color: AppColors.textSecondary,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ThemePreferenceTile extends StatelessWidget {
  const _ThemePreferenceTile({
    required this.isDarkMode,
    required this.onToggle,
  });

  final bool isDarkMode;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Icon(
                isDarkMode ? Icons.dark_mode : Icons.light_mode,
                color: AppColors.textPrimary,
                size: 20,
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Theme',
                    style: AppTextStyles.bodyMedium.copyWith(
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    isDarkMode ? 'Dark mode' : 'Light mode',
                    style: AppTextStyles.labelLarge.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ],
          ),
          Switch(
            value: isDarkMode,
            onChanged: (_) => onToggle(),
            activeThumbColor: AppColors.primary,
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label.toUpperCase(),
      style: AppTextStyles.labelLarge.copyWith(
        color: AppColors.textSecondary,
        letterSpacing: 1.0,
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.borderActive),
      ),
      child: child,
    );
  }
}

class _ProtocolTile extends StatelessWidget {
  const _ProtocolTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: AppColors.surface.withAlpha(130),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: AppColors.textSecondary),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: AppTextStyles.headlineMedium.copyWith(fontSize: 18),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: AppTextStyles.labelLarge.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 12), trailing!],
        ],
      ),
    );
  }
}

class _DataBlock extends StatelessWidget {
  const _DataBlock({
    required this.label,
    required this.value,
    this.canCopy = false,
    this.copyValue,
  });

  final String label;
  final String value;
  final bool canCopy;
  final String? copyValue;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label.toUpperCase(),
          style: AppTextStyles.labelSmall.copyWith(
            color: AppColors.textSecondary,
            letterSpacing: 0.8,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
          decoration: BoxDecoration(
            color: AppColors.background,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  value,
                  style: AppTextStyles.labelLarge.copyWith(
                    color: AppColors.textPrimary,
                    height: 1.5,
                  ),
                ),
              ),
              if (canCopy && copyValue != null)
                IconButton(
                  onPressed: () => _copyValue(context, label, copyValue!),
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  color: AppColors.textSecondary,
                  tooltip: 'Copy $label',
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _KeyValueGrid extends StatelessWidget {
  const _KeyValueGrid({required this.items});

  final List<_KeyValueItem> items;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 20,
      runSpacing: 16,
      children: items
          .map(
            (item) => SizedBox(
              width: 140,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.label.toUpperCase(),
                    style: AppTextStyles.labelSmall.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    item.value,
                    style: AppTextStyles.labelLarge.copyWith(
                      color: AppColors.textPrimary,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
          )
          .toList(growable: false),
    );
  }
}

class _KeyValueItem {
  const _KeyValueItem({required this.label, required this.value});

  final String label;
  final String value;
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withAlpha(110)),
      ),
      child: Text(
        label,
        style: AppTextStyles.labelMedium.copyWith(color: color),
      ),
    );
  }
}

void _copyValue(BuildContext context, String label, String value) {
  Clipboard.setData(ClipboardData(text: value));
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text('$label copied')));
}

String _formatDateTime(DateTime value) {
  final local = value.toLocal();
  final year = local.year.toString().padLeft(4, '0');
  final month = local.month.toString().padLeft(2, '0');
  final day = local.day.toString().padLeft(2, '0');
  final hour = local.hour.toString().padLeft(2, '0');
  final minute = local.minute.toString().padLeft(2, '0');
  return '$year-$month-$day $hour:$minute';
}

String _formatTime(DateTime? value) {
  if (value == null) {
    return '--:--';
  }

  final local = value.toLocal();
  final hour = local.hour.toString().padLeft(2, '0');
  final minute = local.minute.toString().padLeft(2, '0');
  return '$hour:$minute';
}

String _formatRemainingSession(Duration value) {
  final bounded = value.isNegative ? Duration.zero : value;
  final minutes = bounded.inMinutes;
  final seconds = bounded.inSeconds.remainder(60);
  return '${minutes.toString().padLeft(2, '0')}m ${seconds.toString().padLeft(2, '0')}s';
}

String _formatSuiBalance(double? sui) {
  if (sui == null) {
    return 'Fetching balance…';
  }
  return sui.toStringAsFixed(4);
}

String _employeeId(IdentityRecord? identity) {
  final key = identity?.publicKeyHex.toUpperCase();
  if (key == null || key.length < 6) {
    return 'OP-UNASSIGNED';
  }

  return 'OP-${key.substring(0, 4)}${key.substring(key.length - 2)}';
}

const String _tenantName = 'Global Audit Corp';
const String _buildLabel = 'TRADE3';
