import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../app.dart';
import '../../../core/router/app_router.dart';
import '../../../core/state/granite_lake_controller.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text_styles.dart';

/// Records made on the account's other devices, kept apart from History.
class OtherDevicesScreen extends StatefulWidget {
  const OtherDevicesScreen({super.key});

  @override
  State<OtherDevicesScreen> createState() => _OtherDevicesScreenState();
}

class _OtherDevicesScreenState extends State<OtherDevicesScreen> {
  bool _isRestoring = false;

  Future<void> _restore() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _isRestoring = true);
    final result = await GraniteLakeScope.of(context).restoreOtherDeviceFiles();
    if (mounted) {
      setState(() => _isRestoring = false);
    }
    final message = result.message;
    if (message != null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final records = GraniteLakeScope.of(context).otherDeviceHistory;
    return Scaffold(
      appBar: AppBar(title: const Text('Other devices')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _isRestoring ? null : _restore,
                icon: const Icon(Icons.settings_backup_restore_rounded),
                label: Text(
                  _isRestoring ? 'RESTORING' : 'RESTORE FILES',
                  style: AppTextStyles.buttonText.copyWith(
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: records.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Text(
                        'Nothing restored from your other devices yet.',
                        textAlign: TextAlign.center,
                        style: AppTextStyles.bodySmall.copyWith(
                          color: AppColors.textMuted,
                        ),
                      ),
                    ),
                  )
                : ListView.separated(
                    itemCount: records.length,
                    separatorBuilder: (context, index) =>
                        Divider(height: 1, color: AppColors.border),
                    itemBuilder: (context, index) =>
                        _RecordTile(record: records[index]),
                  ),
          ),
        ],
      ),
    );
  }
}

class _RecordTile extends StatelessWidget {
  const _RecordTile({required this.record});

  final AttestationRecord record;

  @override
  Widget build(BuildContext context) {
    final wallet = record.walletAddress;
    final shortWallet = wallet.length > 12
        ? '${wallet.substring(0, 6)}…${wallet.substring(wallet.length - 4)}'
        : wallet;
    final date = record.capturedAt.toLocal().toString().substring(0, 10);
    return ListTile(
      leading: Icon(
        record.isFile ? Icons.insert_drive_file_rounded : Icons.photo_outlined,
        color: AppColors.textMuted,
      ),
      title: Text(
        record.assetName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppTextStyles.bodyMedium.copyWith(color: AppColors.textPrimary),
      ),
      subtitle: Text(
        '$date · Secure ID $shortWallet',
        style: AppTextStyles.bodySmall.copyWith(color: AppColors.textSecondary),
      ),
      onTap: () => context.push(AppRoutes.historyDetail, extra: record),
    );
  }
}
