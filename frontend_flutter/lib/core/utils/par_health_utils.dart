import 'package:flutter/material.dart';

import '../theme/icare_theme_tokens.dart';

enum ParHealthTier { healthy, watch, critical }

class ParHealthBand {
  final ParHealthTier tier;
  final String label;
  final String rangeHint;

  const ParHealthBand({
    required this.tier,
    required this.label,
    required this.rangeHint,
  });

  bool get isHealthy => tier == ParHealthTier.healthy;
  bool get isWatch => tier == ParHealthTier.watch;
  bool get isCritical => tier == ParHealthTier.critical;

  Color dotColor(IcareSurfaceTokens tokens) {
    switch (tier) {
      case ParHealthTier.healthy:
        return tokens.successDot;
      case ParHealthTier.watch:
        return tokens.warningDot;
      case ParHealthTier.critical:
        return tokens.dangerDot;
    }
  }

  Color textColor(IcareSurfaceTokens tokens) {
    switch (tier) {
      case ParHealthTier.healthy:
        return tokens.successText;
      case ParHealthTier.watch:
        return tokens.warningText;
      case ParHealthTier.critical:
        return tokens.dangerText;
    }
  }

  Color backgroundColor(IcareSurfaceTokens tokens) {
    switch (tier) {
      case ParHealthTier.healthy:
        return tokens.successBg;
      case ParHealthTier.watch:
        return tokens.warningBg;
      case ParHealthTier.critical:
        return tokens.dangerBg;
    }
  }

  Color borderColor(IcareSurfaceTokens tokens) {
    switch (tier) {
      case ParHealthTier.healthy:
        return tokens.successBorder;
      case ParHealthTier.watch:
        return tokens.warningBorder;
      case ParHealthTier.critical:
        return tokens.dangerBorder;
    }
  }
}

/// Parses either a numeric PAR or string percentage ("3.33%") into a double.
double parseParPct(dynamic raw) {
  if (raw == null) return 0.0;
  if (raw is num) return raw.toDouble();
  final cleaned = raw.toString().replaceAll('%', '').trim();
  return double.tryParse(cleaned) ?? 0.0;
}

/// Canonical 3-tier PAR health classification across CO, BM, AM, Admin, and Reports:
///   0.0% - 5.0%  -> Healthy (Green)
///   5.01% - 10%  -> Watch (Amber)
///   > 10.0%      -> Critical (Red)
ParHealthBand classifyParHealth(double parPct) {
  if (parPct <= 5.0) {
    return const ParHealthBand(
      tier: ParHealthTier.healthy,
      label: 'Healthy',
      rangeHint: 'Within 5% Target',
    );
  }
  if (parPct <= 10.0) {
    return const ParHealthBand(
      tier: ParHealthTier.watch,
      label: 'Watch',
      rangeHint: 'Watch (5% - 10%)',
    );
  }
  return const ParHealthBand(
    tier: ParHealthTier.critical,
    label: 'Critical',
    rangeHint: 'Above 10% Limit',
  );
}
