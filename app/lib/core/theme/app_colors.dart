import 'package:flutter/material.dart';

import '../state/granite_lake_controller.dart';

/// Trade3 design system tokens (variables.css). Comments name the source token.
abstract final class AppColorsDark {
  static const Color primary = Color(0xFF8F61D9); // violet-300
  static const Color primaryDim = Color(0xFF3B128D); // violet-500
  static const Color secondary = Color(0xFFFB6E4C); // orange-400
  static const Color tertiary = Color(0xFFD43E1D); // orange-600
  static const Color actionFill = Color(0xFFFB6E4C); // secondary
  static const Color actionText = Color(0xFFFFFFFF); // on-primary
  static const Color background = Color(0xFF060430); // ground
  static const Color surface = Color(0xFF333385); // ground-elevated
  static const Color surfaceElevated = Color(0xFF0B0840); // layer
  static const Color surfaceOverlay = Color(0xFF1A1660); // ground-hover
  static const Color border = Color(0xFF1A1660); // border-dark
  static const Color borderActive = Color(0xFF8F61D9); // violet-300
  static const Color textPrimary = Color(0xFFEEEEF8); // body
  static const Color textSecondary = Color(0xFF9997C5); // tertiary
  static const Color textMuted = Color(0xFF9997C5); // caption
  static const Color textSuccess = Color(0xFF17CD9A); // semantic-success
  static const Color textWarning = Color(0xFFF79022); // semantic-warning
  static const Color statusActive = Color(0xFF17CD9A); // semantic-success
  static const Color statusEncrypt = Color(0xFF8F61D9); // semantic-info
  static const Color statusError = Color(0xFFFF5A7D); // semantic-danger
  static const Color scrim = Color(0x99000000); // overlay
}

abstract final class AppColorsLight {
  static const Color primary = Color(0xFF3B128D); // violet-500
  static const Color primaryDim = Color(0xFF310E7A); // violet-600
  static const Color secondary = Color(0xFFF75835); // orange-500
  static const Color tertiary = Color(0xFFD43E1D); // orange-600
  static const Color actionFill = Color(0xFFF75835); // secondary
  static const Color actionText = Color(0xFFFFFFFF); // on-primary
  static const Color background = Color(0xFFFDF5EF); // ground
  static const Color surface = Color(0xFFFAE9DA); // ground-elevated
  static const Color surfaceElevated = Color(0xFFFFFFFF); // layer
  static const Color surfaceOverlay = Color(0xFFF0EAFA); // violet-50
  static const Color border = Color(0xFFF5D7BF); // cream-300
  static const Color borderActive = Color(0xFFD8C4F3); // violet-100
  static const Color textPrimary = Color(0xFF040220); // body
  static const Color textSecondary = Color(0xFF4A4870); // tertiary
  static const Color textMuted = Color(0xFF8885AA); // caption
  static const Color textSuccess = Color(0xFF0EB384); // semantic-success
  static const Color textWarning = Color(0xFFF79022); // semantic-warning
  static const Color statusActive = Color(0xFF0EB384); // semantic-success
  static const Color statusEncrypt = Color(0xFF3B128D); // semantic-info
  static const Color statusError = Color(0xFFD32F2F); // semantic-danger
  static const Color scrim = Color(0x99000000); // overlay
}

abstract final class AppColors {
  static bool get _isDarkMode =>
      GraniteLakeController.current?.isDarkMode ?? false;

  static Color get primary =>
      _isDarkMode ? AppColorsDark.primary : AppColorsLight.primary;
  static Color get primaryDim =>
      _isDarkMode ? AppColorsDark.primaryDim : AppColorsLight.primaryDim;
  static Color get secondary =>
      _isDarkMode ? AppColorsDark.secondary : AppColorsLight.secondary;
  static Color get tertiary =>
      _isDarkMode ? AppColorsDark.tertiary : AppColorsLight.tertiary;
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
