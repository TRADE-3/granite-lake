import 'package:flutter/material.dart';

import '../state/granite_lake_controller.dart';

/// Trade3 design system tokens (DESIGN.html). Comments name the source token.
abstract final class AppColorsDark {
  static const Color actionFill = Color(0xFF6A35C5); // primary
  static const Color actionText = Color(0xFFFFFFFF); // primary-foreground
  static const Color background = Color(0xFF0D0D0D); // background
  static const Color surface = Color(0xFF2C2C2C); // muted
  static const Color surfaceElevated = Color(0xFF0D0D0D); // background (cards)
  static const Color surfaceOverlay = Color(0xFF1A0748); // accent
  static const Color border = Color(0xFF424242); // border
  static const Color borderActive = Color(0xFF6B21A8); // wallet-border
  static const Color textPrimary = Color(0xFFFFFFFF); // foreground
  static const Color textSecondary = Color(0xFF9E9E9E); // muted-foreground
  static const Color textMuted = Color(0xFF9E9E9E); // muted-foreground
  static const Color textSuccess = Color(0xFF4ADE80); // constructive-foreground
  static const Color textWarning = Color(0xFFEAB308); // alert-foreground
  static const Color statusActive = Color(
    0xFF4ADE80,
  ); // constructive-foreground
  static const Color statusEncrypt = Color(0xFFA855F7); // wallet-foreground
  static const Color statusError = Color(0xFFF87171); // destructive-foreground
  static const Color scrim = Color(0x99000000); // overlay
}

abstract final class AppColorsLight {
  static const Color actionFill = Color(0xFF6A35C5); // primary
  static const Color actionText = Color(0xFFFFFFFF); // primary-foreground
  static const Color background = Color(0xFFFFFFFF); // background
  static const Color surface = Color(0xFFF0F0F0); // muted
  static const Color surfaceElevated = Color(0xFFFFFFFF); // background (cards)
  static const Color surfaceOverlay = Color(0xFFF0EAFA); // accent
  static const Color border = Color(0xFFD9D9D9); // border
  static const Color borderActive = Color(0xFFD8B4FE); // wallet-border
  static const Color textPrimary = Color(0xFF1A0748); // foreground
  static const Color textSecondary = Color(0xFF757575); // muted-foreground
  static const Color textMuted = Color(0xFF757575); // muted-foreground
  static const Color textSuccess = Color(0xFF16A34A); // constructive-foreground
  static const Color textWarning = Color(0xFFCA8A04); // alert-foreground
  static const Color statusActive = Color(
    0xFF16A34A,
  ); // constructive-foreground
  static const Color statusEncrypt = Color(0xFF3B128D); // accent-foreground
  static const Color statusError = Color(0xFFEF4444); // destructive-foreground
  static const Color scrim = Color(0x99000000); // overlay
}

abstract final class AppColors {
  // Brand palette
  static const Color primary = Color(0xFF6A35C5); // primary
  static const Color primaryDim = Color(0xFF3B128D); // accent-foreground
  static const Color secondary = Color(0xFFF75835); // secondary-foreground
  static const Color tertiary = Color(0xFFD43E1D); // pressed orange

  static bool get _isDarkMode =>
      GraniteLakeController.current?.isDarkMode ?? false;

  static Color get actionFill =>
      _isDarkMode ? AppColorsDark.actionFill : AppColorsLight.actionFill;
  static Color get actionText =>
      _isDarkMode ? AppColorsDark.actionText : AppColorsLight.actionText;
  static Color get background =>
      _isDarkMode ? AppColorsDark.background : AppColorsLight.background;
  static Color get surface =>
      _isDarkMode ? AppColorsDark.surface : AppColorsLight.surface;
  static Color get surfaceElevated => _isDarkMode
      ? AppColorsDark.surfaceElevated
      : AppColorsLight.surfaceElevated;
  static Color get surfaceOverlay => _isDarkMode
      ? AppColorsDark.surfaceOverlay
      : AppColorsLight.surfaceOverlay;
  static Color get border =>
      _isDarkMode ? AppColorsDark.border : AppColorsLight.border;
  static Color get borderActive =>
      _isDarkMode ? AppColorsDark.borderActive : AppColorsLight.borderActive;
  static Color get textPrimary =>
      _isDarkMode ? AppColorsDark.textPrimary : AppColorsLight.textPrimary;
  static Color get textSecondary =>
      _isDarkMode ? AppColorsDark.textSecondary : AppColorsLight.textSecondary;
  static Color get textMuted =>
      _isDarkMode ? AppColorsDark.textMuted : AppColorsLight.textMuted;
  static Color get textSuccess =>
      _isDarkMode ? AppColorsDark.textSuccess : AppColorsLight.textSuccess;
  static Color get textWarning =>
      _isDarkMode ? AppColorsDark.textWarning : AppColorsLight.textWarning;
  static Color get statusActive =>
      _isDarkMode ? AppColorsDark.statusActive : AppColorsLight.statusActive;
  static Color get statusEncrypt =>
      _isDarkMode ? AppColorsDark.statusEncrypt : AppColorsLight.statusEncrypt;
  static Color get statusError =>
      _isDarkMode ? AppColorsDark.statusError : AppColorsLight.statusError;
  static Color get scrim =>
      _isDarkMode ? AppColorsDark.scrim : AppColorsLight.scrim;
}
