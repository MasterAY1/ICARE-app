import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/auth_controller.dart';
import '../../../core/auth/auth_state.dart';
import '../../../core/theme/icare_spacing.dart';
import '../../../core/theme/icare_theme_tokens.dart';
import '../../../core/theme/theme_controller.dart';
import '../../onboarding/presentation/branch_onboarding_portal_screen.dart';
import '../../onboarding/presentation/credit_officer_portal_screen.dart';
import '../../shared/presentation/co_app_scaffold.dart';
import 'widgets/auth_entry_components.dart';
import 'widgets/icare_brand_crest.dart';

/// Unified Institutional Authentication & Onboarding Entry Screen for ICARE Core Banking.
///
/// Supports four live workflows against existing backend APIs:
/// 1. Staff Sign-In (`POST /api/v1/auth/login`)
/// 2. First-Time Account Activation / Password Setup (`POST /api/v1/auth/change-initial-password`)
/// 3. Two-Factor Authentication Challenge (`POST /api/v1/auth/mfa/challenge`)
/// 4. Token-Gated Branch & Credit Officer Onboarding Access
class LoginScreen extends ConsumerStatefulWidget {
  final AuthEntryMode initialMode;

  const LoginScreen({
    super.key,
    this.initialMode = AuthEntryMode.signIn,
  });

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen>
    with TickerProviderStateMixin {
  final TextEditingController _usernameController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _tokenController = TextEditingController();
  final TextEditingController _mfaCodeController = TextEditingController();
  final TextEditingController _currentPasswordController =
      TextEditingController();
  final TextEditingController _newPasswordController = TextEditingController();
  final TextEditingController _confirmPasswordController =
      TextEditingController();
  final TextEditingController _fpIdentifierCtrl = TextEditingController();
  final TextEditingController _fpCodeCtrl = TextEditingController();
  final TextEditingController _fpNewPwCtrl = TextEditingController();
  final TextEditingController _fpConfirmPwCtrl = TextEditingController();

  final FocusNode _usernameFocus = FocusNode();
  final FocusNode _passwordFocus = FocusNode();
  final FocusNode _mfaCodeFocus = FocusNode();
  final FocusNode _newPasswordFocus = FocusNode();
  final CancelToken _warmUpCancelToken = CancelToken();

  late AuthEntryMode _entryMode;

  bool _forgotPasswordMode = false;
  int _forgotPasswordStep = 0;
  bool _fpBusy = false;
  String? _fpInfoMessage;
  String? _mfaResendNotice;
  String? _loginSuccessNotice;
  int _resendCooldownSeconds = 0;
  Timer? _resendTimer;

  bool _obscurePassword = true;
  bool _obscureCurrentPassword = true;
  bool _obscureNewPassword = true;
  bool _obscureConfirmPassword = true;
  bool _obscureFpNewPw = true;
  bool _obscureFpConfirmPw = true;
  String? _localValidationError;

  late final AnimationController _entranceCtrl;
  late final AnimationController _shakeCtrl;
  late final Animation<double> _cardFade;
  late final Animation<Offset> _cardSlide;

  bool _disableAnimations = false;

  @override
  void initState() {
    super.initState();
    _entryMode = widget.initialMode;

    _entranceCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
    );
    _cardFade = CurvedAnimation(
      parent: _entranceCtrl,
      curve: Curves.easeOut,
    );
    _cardSlide = Tween<Offset>(
      begin: const Offset(0, 0.035),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(
        parent: _entranceCtrl,
        curve: Curves.easeOutCubic,
      ),
    );

    _shakeCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        ref
            .read(authControllerProvider.notifier)
            .warmUpServer(cancelToken: _warmUpCancelToken),
      );
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool reduced = MediaQuery.disableAnimationsOf(context);
    _disableAnimations = reduced;

    if (reduced) {
      _entranceCtrl.value = 1.0;
    } else if (!_entranceCtrl.isCompleted && !_entranceCtrl.isAnimating) {
      _entranceCtrl.forward();
    }
  }

  @override
  void dispose() {
    _warmUpCancelToken.cancel();
    _resendTimer?.cancel();
    _usernameController.dispose();
    _passwordController.dispose();
    _tokenController.dispose();
    _mfaCodeController.dispose();
    _currentPasswordController.dispose();
    _newPasswordController.dispose();
    _confirmPasswordController.dispose();
    _fpIdentifierCtrl.dispose();
    _fpCodeCtrl.dispose();
    _fpNewPwCtrl.dispose();
    _fpConfirmPwCtrl.dispose();
    _usernameFocus.dispose();
    _passwordFocus.dispose();
    _mfaCodeFocus.dispose();
    _newPasswordFocus.dispose();
    _entranceCtrl.dispose();
    _shakeCtrl.dispose();
    super.dispose();
  }

  void _startResendCooldown([int seconds = 60]) {
    _resendTimer?.cancel();
    if (!mounted || seconds <= 0) {
      setState(() => _resendCooldownSeconds = 0);
      return;
    }
    setState(() => _resendCooldownSeconds = seconds);
    _resendTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_resendCooldownSeconds <= 1) {
        timer.cancel();
        setState(() => _resendCooldownSeconds = 0);
      } else {
        setState(() => _resendCooldownSeconds -= 1);
      }
    });
  }

  Future<void> _handleResendMfaCode() async {
    if (_resendCooldownSeconds > 0) return;
    setState(() {
      _localValidationError = null;
      _mfaResendNotice = null;
    });
    final res = await ref.read(authControllerProvider.notifier).resendMfaCode();
    if (!mounted) return;
    if (res.success) {
      setState(() => _mfaResendNotice = res.message);
      _startResendCooldown(res.cooldownSeconds > 0 ? res.cooldownSeconds : 60);
    } else {
      if (res.cooldownSeconds > 0) {
        _startResendCooldown(res.cooldownSeconds);
      }
      _triggerErrorShake(res.message);
    }
  }

  Future<void> _handleForgotPasswordRequest({bool stayOnCodeStep = false}) async {
    final identifier = _fpIdentifierCtrl.text.trim();
    if (identifier.length < 2) {
      _triggerErrorShake('Enter your staff username or verified email address.');
      return;
    }
    setState(() {
      _fpBusy = true;
      _localValidationError = null;
      _fpInfoMessage = null;
    });
    final res = await ref
        .read(authControllerProvider.notifier)
        .requestForgotPasswordOtp(identifier);
    if (!mounted) return;
    setState(() {
      _fpBusy = false;
      if (res.success) {
        _fpInfoMessage = res.message;
        _forgotPasswordStep = 1;
      } else if (stayOnCodeStep) {
        _forgotPasswordStep = 1;
      }
    });
    if (res.success) {
      _startResendCooldown(60);
    } else {
      _triggerErrorShake(res.message);
    }
  }

  Future<void> _handleForgotPasswordConfirm() async {
    final identifier = _fpIdentifierCtrl.text.trim();
    final code = _fpCodeCtrl.text.trim();
    final newPw = _fpNewPwCtrl.text.trim();
    final confPw = _fpConfirmPwCtrl.text.trim();

    if (identifier.length < 2) {
      _triggerErrorShake('Enter your staff username or verified email address.');
      return;
    }
    if (code.length < 6) {
      _triggerErrorShake('Enter the 6-digit verification code sent to your email.');
      return;
    }
    if (newPw.length < 8) {
      _triggerErrorShake('New password must be at least 8 characters long.');
      return;
    }
    if (newPw != confPw) {
      _triggerErrorShake('Password confirmation does not match.');
      return;
    }

    setState(() {
      _fpBusy = true;
      _localValidationError = null;
      _fpInfoMessage = null;
    });
    final res = await ref.read(authControllerProvider.notifier).confirmForgotPassword(
          identifier: identifier,
          code: code,
          newPassword: newPw,
        );
    if (!mounted) return;
    if (res.success) {
      _resendTimer?.cancel();
      setState(() {
        _fpBusy = false;
        _forgotPasswordMode = false;
        _forgotPasswordStep = 0;
        _resendCooldownSeconds = 0;
        _fpInfoMessage = null;
        _loginSuccessNotice = res.message;
        _fpCodeCtrl.clear();
        _fpNewPwCtrl.clear();
        _fpConfirmPwCtrl.clear();
      });
    } else {
      setState(() => _fpBusy = false);
      _triggerErrorShake(res.message);
    }
  }

  void _triggerErrorShake(String message) {
    if (mounted) {
      setState(() => _localValidationError = message);
    }
    if (!_disableAnimations) {
      _shakeCtrl.forward(from: 0.0);
    }
  }

  void _clearChallengeInputs() {
    _mfaCodeController.clear();
    _currentPasswordController.clear();
    _newPasswordController.clear();
    _confirmPasswordController.clear();
    _obscureCurrentPassword = true;
    _obscureNewPassword = true;
    _obscureConfirmPassword = true;
  }

  Future<void> _handleLogin() async {
    final String username = _usernameController.text.trim();
    final String password = _passwordController.text;

    if (username.isEmpty) {
      _triggerErrorShake('Please enter your staff username to continue.');
      _usernameFocus.requestFocus();
      return;
    }
    if (password.isEmpty) {
      _triggerErrorShake('Please enter your password to continue.');
      _passwordFocus.requestFocus();
      return;
    }

    setState(() {
      _localValidationError = null;
      _loginSuccessNotice = null;
    });
    await ref.read(authControllerProvider.notifier).login(
          username: username,
          password: password,
        );
  }

  Future<void> _handleMfaSubmit() async {
    final String code = _mfaCodeController.text.trim();
    if (code.isEmpty) {
      _triggerErrorShake(
          'Please enter your 6-digit verification or recovery code.');
      _mfaCodeFocus.requestFocus();
      return;
    }

    setState(() => _localValidationError = null);
    await ref
        .read(authControllerProvider.notifier)
        .submitMfaChallenge(code: code);
  }

  Future<void> _handleInitialPasswordSubmit() async {
    final String currentPassword = _currentPasswordController.text;
    final String newPassword = _newPasswordController.text.trim();
    final String confirmPassword = _confirmPasswordController.text.trim();

    if (currentPassword.trim().isEmpty) {
      _triggerErrorShake('Please enter your temporary or current password.');
      return;
    }
    if (newPassword.length < 8) {
      _triggerErrorShake(
          'Your new password must be at least 8 characters long.');
      return;
    }
    if (newPassword == currentPassword.trim()) {
      _triggerErrorShake(
        'Your new password cannot match the temporary password.',
      );
      return;
    }
    if (newPassword != confirmPassword) {
      _triggerErrorShake('Password confirmation does not match.');
      return;
    }

    setState(() => _localValidationError = null);
    await ref.read(authControllerProvider.notifier).submitInitialPasswordChange(
          currentPassword: currentPassword,
          newPassword: newPassword,
        );
  }

  void _handleCancelChallenge() {
    _resendTimer?.cancel();
    _clearChallengeInputs();
    setState(() {
      _localValidationError = null;
      _mfaResendNotice = null;
      _resendCooldownSeconds = 0;
    });
    ref.read(authControllerProvider.notifier).cancelChallenge();
  }

  void _handleOnboardingTokenSubmit() {
    final String token = _tokenController.text.trim();
    if (token.isEmpty) {
      _triggerErrorShake(
        'Enter your onboarding token or select Branch Portal / Officer Portal below.',
      );
      return;
    }
    setState(() => _localValidationError = null);

    if (token.startsWith('onb_co_')) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => CreditOfficerPortalScreen(coToken: token),
        ),
      );
      return;
    }

    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BranchOnboardingPortalScreen(token: token),
      ),
    );
  }

  void _openBranchPortal() {
    setState(() => _localValidationError = null);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const BranchOnboardingPortalScreen(token: ''),
      ),
    );
  }

  void _openOfficerPortal() {
    setState(() => _localValidationError = null);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const CreditOfficerPortalScreen(coToken: ''),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AuthState>(authControllerProvider, (previous, next) {
      if (next is AuthStateAuthenticated) {
        _passwordController.clear();
        _clearChallengeInputs();
        Navigator.of(context).pushReplacement(
          MaterialPageRoute<void>(builder: (_) => const CoAppScaffold()),
        );
      } else if (next is AuthStatePasswordChangeRequired) {
        if (previous is! AuthStatePasswordChangeRequired) {
          _clearChallengeInputs();
          if (_passwordController.text.isNotEmpty) {
            _currentPasswordController.text = _passwordController.text;
          }
          _localValidationError = null;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _newPasswordFocus.requestFocus();
          });
        } else if (next.errorMessage != null &&
            next.errorMessage != (previous).errorMessage) {
          if (!_disableAnimations) _shakeCtrl.forward(from: 0.0);
        }
      } else if (next is AuthStateMfaRequired) {
        if (previous is! AuthStateMfaRequired) {
          _mfaCodeController.clear();
          _localValidationError = null;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _mfaCodeFocus.requestFocus();
          });
        } else if (next.errorMessage != null &&
            next.errorMessage != (previous).errorMessage) {
          if (!_disableAnimations) _shakeCtrl.forward(from: 0.0);
        }
      } else if (next is AuthStateError) {
        if (!_disableAnimations) {
          _shakeCtrl.forward(from: 0.0);
        }
      }
    });

    final AuthState authState = ref.watch(authControllerProvider);
    final tokens = IcareSurfaceTokens.of(context);

    return Scaffold(
      backgroundColor: tokens.canvas,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final bool isSplitDesktop =
              constraints.maxWidth >= IcareSpacing.breakpointTablet;

          if (isSplitDesktop) {
            return _buildDesktopSplitLayout(authState, constraints);
          }
          return _buildMobileLayout(authState);
        },
      ),
    );
  }

  /// Desktop / Landscape Tablet Split Architecture:
  /// Theme-aware Institutional Story Canopy (left) + Clean High-Clarity Auth Workspace (right).
  Widget _buildDesktopSplitLayout(
    AuthState authState,
    BoxConstraints constraints,
  ) {
    final tokens = IcareSurfaceTokens.of(context);
    final bool isCompactMobile = false;

    return Row(
      children: [
        // Left Brand Canopy
        Expanded(
          flex: 45,
          child: Container(
            height: constraints.maxHeight,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: tokens.heroGradientColors,
              ),
            ),
            child: Stack(
              children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: IcareEmeraldBackdropPainter(
                      alignmentYFactor: 0.26,
                      accentColor: tokens.brandAccent,
                    ),
                  ),
                ),
                SafeArea(
                  child: Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 40,
                        vertical: 32,
                      ),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 468),
                        child: _buildDesktopBrandPanel(),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),

        // Right Clean Auth Workspace
        Expanded(
          flex: 55,
          child: Stack(
            children: [
              Positioned.fill(
                child: ColoredBox(color: tokens.canvas),
              ),
              Positioned(
                top: 0,
                right: 0,
                child: SafeArea(
                  bottom: false,
                  left: false,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 16, right: 20),
                    child: _buildThemeToggleButton(),
                  ),
                ),
              ),
              SafeArea(
                child: Center(
                  child: SingleChildScrollView(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 36,
                      vertical: 28,
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 448),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildAnimatedEntryCard(
                            authState,
                            isCompactMobile: isCompactMobile,
                          ),
                          const SizedBox(height: 16),
                          _buildTrustCaption(),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Mobile / Compact Portrait Layout:
  /// Clean canvas-first header with ambient radial wash, compact brand lockup,
  /// floating 20px auth surface, and whisper-quiet trust caption.
  Widget _buildMobileLayout(AuthState authState) {
    final tokens = IcareSurfaceTokens.of(context);
    final double screenWidth = MediaQuery.sizeOf(context).width;
    final bool isCompactMobile = screenWidth < IcareSpacing.breakpointMobile;

    return ColoredBox(
      color: tokens.canvas,
      child: Stack(
        children: [
          Positioned(
            top: -120,
            left: -80,
            right: -80,
            height: 320,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: Alignment.topCenter,
                    radius: 0.95,
                    colors: [
                      tokens.brandPrimary
                          .withValues(alpha: tokens.isDark ? 0.14 : 0.06),
                      tokens.canvas.withValues(alpha: 0.0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          CustomScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            physics: const ClampingScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      isCompactMobile ? 16 : 24,
                      isCompactMobile ? 12 : 16,
                      isCompactMobile ? 16 : 24,
                      isCompactMobile ? 12 : 18,
                    ),
                    child: Column(
                      children: [
                        const IcareBrandCrest(
                          size: 52,
                          heroTag: 'icare_brand_crest',
                          animateSweep: false,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'ICARE',
                          style: TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.w800,
                            color: tokens.textPrimary,
                            letterSpacing: 3.0,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Core Banking & Field Operations',
                          textAlign: TextAlign.center,
                          softWrap: true,
                          style: TextStyle(
                            color: tokens.textMuted,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      isCompactMobile ? 14 : 24,
                      4,
                      isCompactMobile ? 14 : 24,
                      20,
                    ),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 448),
                        child: Column(
                          children: [
                            _buildAnimatedEntryCard(
                              authState,
                              isCompactMobile: isCompactMobile,
                            ),
                            const SizedBox(height: 16),
                            _buildTrustCaption(),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          Positioned(
            top: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              left: false,
              child: Padding(
                padding: const EdgeInsets.only(top: 10, right: 14),
                child: _buildThemeToggleButton(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildThemeToggleButton() {
    final tokens = IcareSurfaceTokens.of(context);
    final bool isDark = tokens.isDark;
    return Semantics(
      button: true,
      label: isDark ? 'Switch to light mode' : 'Switch to dark mode',
      child: Material(
        color: tokens.surface,
        shape: const CircleBorder(),
        elevation: 0,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: () {
            ref
                .read(themeControllerProvider.notifier)
                .setThemeMode(isDark ? ThemeMode.light : ThemeMode.dark);
          },
          child: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: tokens.borderSubtle.withValues(alpha: 0.9),
                width: 0.8,
              ),
            ),
            alignment: Alignment.center,
            child: Icon(
              isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
              size: 18,
              color: tokens.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopBrandPanel() {
    final tokens = IcareSurfaceTokens.of(context);
    final Color brightAccent =
        Color.lerp(Colors.white, tokens.brandAccent, 0.55)!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const IcareBrandCrest(
              size: 68,
              heroTag: 'icare_brand_crest',
              animateSweep: false,
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      'EST. 2006 • SOUTH-WEST NIGERIA',
                      style: TextStyle(
                        color: brightAccent,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.0,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'ICARE Core Banking',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      letterSpacing: -0.2,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 28),
        RichText(
          text: TextSpan(
            style: const TextStyle(
              fontSize: 32,
              fontWeight: FontWeight.w800,
              color: Colors.white,
              letterSpacing: -0.7,
              height: 1.18,
            ),
            children: [
              const TextSpan(text: 'Empowering Communities,\n'),
              TextSpan(
                text: 'Growing Together',
                style: TextStyle(color: brightAccent),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Text(
          '"Building a better community through inspiration, motivation and empowerment"',
          style: TextStyle(
            color: tokens.heroLabelMuted,
            fontSize: 13.5,
            fontWeight: FontWeight.w500,
            fontStyle: FontStyle.italic,
            height: 1.45,
          ),
        ),
        const SizedBox(height: 20),
        Text(
          'ICARE (Initiative for Community Advancement, Relief and Empowerment) operates across South-Western Nigeria, supporting micro-credit programmes for traders and artisans, asset acquisition schemes, and community empowerment.',
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.80),
            fontSize: 13,
            height: 1.6,
          ),
        ),
        const SizedBox(height: 22),
        Container(
          width: 52,
          height: 2,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [brightAccent, Colors.transparent],
            ),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(height: 18),
        Text(
          'OUR VISION',
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.62),
            fontSize: 10,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.4,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'To be among the foremost catalysts in initiating and implementing sustainable programmes focused on empowering people for growth and self-reliance.',
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.90),
            fontSize: 12.5,
            height: 1.55,
          ),
        ),
        const SizedBox(height: 18),
        const Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _BrandValueChip('Integrity'),
            _BrandValueChip('Commitment'),
            _BrandValueChip('Competence'),
            _BrandValueChip('Teamwork'),
          ],
        ),
        const SizedBox(height: 24),
        Container(
          padding: const EdgeInsets.only(top: 14),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.location_on_outlined,
                size: 15,
                color: brightAccent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Headquarters: 7 Ibifiele Street, Aiyegbami, Sagamu, Ogun State, Nigeria',
                  softWrap: true,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.78),
                    fontSize: 11.5,
                    height: 1.45,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAnimatedEntryCard(
    AuthState authState, {
    required bool isCompactMobile,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    final bool isLoading = authState is AuthStateLoading ||
        (authState is AuthStateMfaRequired && authState.isSubmitting) ||
        (authState is AuthStatePasswordChangeRequired &&
            authState.isSubmitting);

    final bool isInChallengeState = authState is AuthStateMfaRequired ||
        authState is AuthStatePasswordChangeRequired ||
        _forgotPasswordMode;

    final double cardRadius = isCompactMobile ? 20.0 : 22.0;

    final Widget card = Container(
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(cardRadius),
        border: Border.all(
          color: tokens.borderSubtle.withValues(alpha: tokens.isDark ? 0.9 : 0.75),
          width: 0.8,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: tokens.isDark ? 0.34 : 0.05),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: tokens.isDark ? 0.16 : 0.02),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      padding: EdgeInsets.symmetric(
        horizontal: isCompactMobile ? 20 : 28,
        vertical: isCompactMobile ? 22 : 26,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildCardHeader(
            authState,
            isCompactMobile: isCompactMobile,
            isInChallengeState: isInChallengeState,
          ),
          if (!isInChallengeState) ...[
            SizedBox(height: isCompactMobile ? 16 : 18),
            IcareAuthModeSegmentedBar(
              activeMode: _entryMode,
              enabled: !isLoading,
              onModeChanged: (mode) {
                if (_entryMode == mode) return;
                setState(() {
                  _entryMode = mode;
                  _localValidationError = null;
                });
              },
            ),
          ],
          SizedBox(height: isCompactMobile ? 18 : 20),
          AnimatedSwitcher(
            duration: _disableAnimations
                ? Duration.zero
                : const Duration(milliseconds: 240),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            child: KeyedSubtree(
              key: ValueKey<String>(_activeBodyKey(authState)),
              child: _buildActiveBody(authState, isLoading),
            ),
          ),
        ],
      ),
    );

    return FadeTransition(
      opacity: _cardFade,
      child: SlideTransition(
        position: _cardSlide,
        child: AnimatedBuilder(
          animation: _shakeCtrl,
          builder: (context, child) {
            final double dx = _disableAnimations
                ? 0.0
                : math.sin(_shakeCtrl.value * math.pi * 5) *
                    (1.0 - _shakeCtrl.value) *
                    8.0;
            return Transform.translate(offset: Offset(dx, 0), child: child);
          },
          child: card,
        ),
      ),
    );
  }

  Widget _buildCardHeader(
    AuthState authState, {
    required bool isCompactMobile,
    required bool isInChallengeState,
  }) {
    String title;
    String subtitle;
    IconData badgeIcon;

    if (authState is AuthStateMfaRequired) {
      final isEmailOtp = authState.mfaMethod == 'email_otp';
      title = 'Two-Factor Verification';
      subtitle = isEmailOtp
          ? (authState.mfaDestination != null
              ? 'Enter the 6-digit code sent to ${authState.mfaDestination}.'
              : 'Enter the 6-digit code sent to your verified email.')
          : 'Enter your 6-digit authenticator or recovery code.';
      badgeIcon = isEmailOtp
          ? Icons.mark_email_read_outlined
          : Icons.verified_user_outlined;
    } else if (authState is AuthStatePasswordChangeRequired) {
      title = 'First-Time Account Activation';
      subtitle = 'Replace your temporary password to continue.';
      badgeIcon = Icons.password_rounded;
    } else if (_forgotPasswordMode) {
      title = 'Password Recovery';
      subtitle = _forgotPasswordStep == 0
          ? 'Receive a 6-digit reset code on your verified email.'
          : 'Enter your reset code and choose a new password.';
      badgeIcon = Icons.mark_email_read_outlined;
    } else if (_entryMode == AuthEntryMode.onboardingAccess) {
      title = 'Branch & Officer Onboarding';
      subtitle = 'Activate a branch or Credit Officer workspace.';
      badgeIcon = Icons.badge_outlined;
    } else {
      title = 'Staff Workspace Sign-In';
      subtitle = 'Sign in to access ledgers and field operations.';
      badgeIcon = Icons.account_balance_outlined;
    }

    final bool showSubtitle = !isCompactMobile || isInChallengeState;
    final tokens = IcareSurfaceTokens.of(context);

    return Row(
      crossAxisAlignment:
          showSubtitle ? CrossAxisAlignment.start : CrossAxisAlignment.center,
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: tokens.brandSoftBg,
            borderRadius: BorderRadius.circular(11),
          ),
          alignment: Alignment.center,
          child: Icon(badgeIcon, size: 19, color: tokens.brandPrimary),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                softWrap: true,
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  color: tokens.textPrimary,
                  letterSpacing: -0.35,
                  height: 1.2,
                ),
              ),
              if (showSubtitle) ...[
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  softWrap: true,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: tokens.textMuted,
                    height: 1.35,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  String _activeBodyKey(AuthState authState) {
    if (authState is AuthStateMfaRequired) return 'state_mfa';
    if (authState is AuthStatePasswordChangeRequired) return 'state_pw_change';
    if (_forgotPasswordMode) return 'mode_forgot_pw_$_forgotPasswordStep';
    return _entryMode == AuthEntryMode.onboardingAccess
        ? 'mode_onboarding'
        : 'mode_signin';
  }

  String? _resolveErrorBanner(AuthState authState) {
    if (_localValidationError != null && _localValidationError!.isNotEmpty) {
      return _localValidationError;
    }
    if (authState is AuthStateError) return authState.message;
    if (authState is AuthStateMfaRequired) return authState.errorMessage;
    if (authState is AuthStatePasswordChangeRequired) {
      return authState.errorMessage;
    }
    return null;
  }

  Widget _buildActiveBody(AuthState authState, bool isLoading) {
    final String? errorMsg = _resolveErrorBanner(authState);

    if (authState is AuthStateMfaRequired) {
      final bool isEmailOtp = authState.mfaMethod == 'email_otp';
      final String mfaTitle = isEmailOtp
          ? 'Email Verification Code Sent'
          : 'Authenticator Verification Required';
      final String mfaDesc = isEmailOtp && authState.mfaDestination != null
          ? 'Code sent to ${authState.mfaDestination}. ${authState.message}'
          : (authState.username.isNotEmpty
              ? '${authState.username}: ${authState.message}'
              : authState.message);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildInfoCallout(
            icon: isEmailOtp
                ? Icons.mark_email_read_outlined
                : Icons.security_rounded,
            title: mfaTitle,
            description: mfaDesc,
          ),
          const SizedBox(height: 14),
          IcareAuthField(
            controller: _mfaCodeController,
            focusNode: _mfaCodeFocus,
            enabled: !isLoading,
            label: 'Verification / Recovery Code',
            hint: 'Enter 6-digit code',
            prefixIcon: Icons.pin_outlined,
            keyboardType: TextInputType.text,
            textInputAction: TextInputAction.done,
            tabularDigits: true,
            onSubmitted: (_) => _handleMfaSubmit(),
          ),
          if (_mfaResendNotice != null) ...[
            const SizedBox(height: 12),
            _buildInfoCallout(
              icon: Icons.check_circle_outline_rounded,
              title: 'Verification Code Resent',
              description: _mfaResendNotice!,
            ),
          ],
          if (errorMsg != null) ...[
            const SizedBox(height: 14),
            _buildErrorBanner(errorMsg),
          ],
          const SizedBox(height: 18),
          IcareTactilePrimaryButton(
            isLoading: isLoading,
            label: 'Verify & Complete Sign-In',
            loadingLabel: 'Verifying...',
            onPressed: _handleMfaSubmit,
          ),
          if (isEmailOtp) ...[
            const SizedBox(height: 8),
            TextButton(
              onPressed: (isLoading || _resendCooldownSeconds > 0)
                  ? null
                  : _handleResendMfaCode,
              child: Text(
                _resendCooldownSeconds > 0
                    ? 'Resend Code (${_resendCooldownSeconds}s)'
                    : 'Resend Verification Code',
                style: TextStyle(
                  color: _resendCooldownSeconds > 0
                      ? IcareSurfaceTokens.of(context).textMuted
                      : IcareSurfaceTokens.of(context).brandPrimary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
          const SizedBox(height: 4),
          TextButton(
            onPressed: isLoading ? null : _handleCancelChallenge,
            child: Text(
              'Cancel & Return to Sign-In',
              style: TextStyle(
                color: IcareSurfaceTokens.of(context).textMuted,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      );
    }

    if (authState is AuthStatePasswordChangeRequired) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildInfoCallout(
            icon: Icons.verified_user_outlined,
            title: 'Complete First-Time Activation',
            description: authState.username.isNotEmpty
                ? '${authState.username}: ${authState.message}'
                : authState.message,
          ),
          const SizedBox(height: 14),
          IcareAuthField(
            controller: _currentPasswordController,
            enabled: !isLoading,
            label: 'Temporary Password',
            hint: 'Enter your temporary password',
            prefixIcon: Icons.lock_clock_outlined,
            obscureText: _obscureCurrentPassword,
            onChanged: (_) => setState(() {}),
            suffixIcon: _visibilityButton(
              obscured: _obscureCurrentPassword,
              tooltip: 'Toggle temporary password visibility',
              onPressed: () {
                setState(
                  () => _obscureCurrentPassword = !_obscureCurrentPassword,
                );
              },
            ),
          ),
          const SizedBox(height: 12),
          IcareAuthField(
            controller: _newPasswordController,
            focusNode: _newPasswordFocus,
            enabled: !isLoading,
            label: 'New Personal Password',
            hint: 'Enter 8 or more characters',
            prefixIcon: Icons.lock_reset_rounded,
            obscureText: _obscureNewPassword,
            onChanged: (_) => setState(() {}),
            suffixIcon: _visibilityButton(
              obscured: _obscureNewPassword,
              tooltip: 'Toggle new password visibility',
              onPressed: () {
                setState(() => _obscureNewPassword = !_obscureNewPassword);
              },
            ),
          ),
          const SizedBox(height: 12),
          IcareAuthField(
            controller: _confirmPasswordController,
            enabled: !isLoading,
            label: 'Confirm New Password',
            hint: 'Re-enter new password',
            prefixIcon: Icons.check_circle_outline_rounded,
            obscureText: _obscureConfirmPassword,
            textInputAction: TextInputAction.done,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _handleInitialPasswordSubmit(),
            suffixIcon: _visibilityButton(
              obscured: _obscureConfirmPassword,
              tooltip: 'Toggle confirmation password visibility',
              onPressed: () {
                setState(
                  () => _obscureConfirmPassword = !_obscureConfirmPassword,
                );
              },
            ),
          ),
          const SizedBox(height: 12),
          PasswordRequirementsChecklist(
            currentPassword: _currentPasswordController.text,
            newPassword: _newPasswordController.text,
            confirmPassword: _confirmPasswordController.text,
          ),
          if (errorMsg != null) ...[
            const SizedBox(height: 14),
            _buildErrorBanner(errorMsg),
          ],
          const SizedBox(height: 18),
          IcareTactilePrimaryButton(
            isLoading: isLoading,
            label: 'Activate Account & Sign In',
            loadingLabel: 'Activating...',
            onPressed: _handleInitialPasswordSubmit,
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: isLoading ? null : _handleCancelChallenge,
            child: Text(
              'Cancel & Return to Sign-In',
              style: TextStyle(
                color: IcareSurfaceTokens.of(context).textMuted,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      );
    }

    if (_forgotPasswordMode) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildInfoCallout(
            icon: Icons.info_outline_rounded,
            title: 'Verified Staff Recovery',
            description:
                'Available for staff with a confirmed email address. Credit Officers should contact their Branch Manager for resets.',
          ),
          const SizedBox(height: 14),
          IcareAuthField(
            controller: _fpIdentifierCtrl,
            enabled: !_fpBusy,
            label: 'Staff Username or Verified Email',
            hint: 'e.g. a.okafor or staff@gmail.com',
            prefixIcon: Icons.alternate_email_rounded,
            keyboardType: TextInputType.emailAddress,
            textInputAction: _forgotPasswordStep == 0
                ? TextInputAction.done
                : TextInputAction.next,
            onSubmitted: _forgotPasswordStep == 0
                ? (_) => _handleForgotPasswordRequest()
                : null,
          ),
          if (_forgotPasswordStep == 1) ...[
            const SizedBox(height: 12),
            IcareAuthField(
              controller: _fpCodeCtrl,
              enabled: !_fpBusy,
              label: '6-Digit Reset Code',
              hint: 'Enter the code from your inbox',
              prefixIcon: Icons.pin_outlined,
              tabularDigits: true,
            ),
            const SizedBox(height: 12),
            IcareAuthField(
              controller: _fpNewPwCtrl,
              enabled: !_fpBusy,
              label: 'New Password (min 8 chars)',
              hint: 'Choose a strong password',
              prefixIcon: Icons.lock_outline_rounded,
              obscureText: _obscureFpNewPw,
              suffixIcon: _visibilityButton(
                obscured: _obscureFpNewPw,
                tooltip: _obscureFpNewPw ? 'Show password' : 'Hide password',
                onPressed: () {
                  setState(() => _obscureFpNewPw = !_obscureFpNewPw);
                },
              ),
            ),
            const SizedBox(height: 12),
            IcareAuthField(
              controller: _fpConfirmPwCtrl,
              enabled: !_fpBusy,
              label: 'Confirm New Password',
              hint: 'Re-enter your new password',
              prefixIcon: Icons.lock_reset_rounded,
              obscureText: _obscureFpConfirmPw,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _handleForgotPasswordConfirm(),
              suffixIcon: _visibilityButton(
                obscured: _obscureFpConfirmPw,
                tooltip: _obscureFpConfirmPw ? 'Show password' : 'Hide password',
                onPressed: () {
                  setState(() => _obscureFpConfirmPw = !_obscureFpConfirmPw);
                },
              ),
            ),
          ],
          if (_fpInfoMessage != null) ...[
            const SizedBox(height: 12),
            _buildInfoCallout(
              icon: Icons.mark_email_read_outlined,
              title: 'Recovery Check',
              description: _fpInfoMessage!,
            ),
          ],
          if (errorMsg != null) ...[
            const SizedBox(height: 12),
            _buildErrorBanner(errorMsg),
          ],
          const SizedBox(height: 16),
          IcareTactilePrimaryButton(
            isLoading: _fpBusy,
            label: _forgotPasswordStep == 0
                ? 'Send 6-Digit Reset Code'
                : 'Reset Password',
            loadingLabel: _forgotPasswordStep == 0
                ? 'Sending code...'
                : 'Resetting...',
            onPressed: _forgotPasswordStep == 0
                ? _handleForgotPasswordRequest
                : _handleForgotPasswordConfirm,
          ),
          const SizedBox(height: 8),
          if (_forgotPasswordStep == 0)
            TextButton(
              onPressed: _fpBusy
                  ? null
                  : () {
                      setState(() {
                        _forgotPasswordStep = 1;
                        _localValidationError = null;
                      });
                    },
              child: Text(
                'Already received a reset code?',
                style: TextStyle(
                  color: IcareSurfaceTokens.of(context).brandPrimary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            )
          else
            TextButton(
              onPressed: (_fpBusy || _resendCooldownSeconds > 0)
                  ? null
                  : () => _handleForgotPasswordRequest(stayOnCodeStep: true),
              child: Text(
                _resendCooldownSeconds > 0
                    ? 'Resend Code (${_resendCooldownSeconds}s)'
                    : 'Resend 6-Digit Reset Code',
                style: TextStyle(
                  color: _resendCooldownSeconds > 0
                      ? IcareSurfaceTokens.of(context).textMuted
                      : IcareSurfaceTokens.of(context).brandPrimary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          TextButton(
            onPressed: _fpBusy
                ? null
                : () {
                    _resendTimer?.cancel();
                    setState(() {
                      _forgotPasswordMode = false;
                      _forgotPasswordStep = 0;
                      _resendCooldownSeconds = 0;
                      _localValidationError = null;
                      _fpInfoMessage = null;
                    });
                  },
            child: Text(
              'Back to Sign-In',
              style: TextStyle(
                color: IcareSurfaceTokens.of(context).textMuted,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      );
    }

    if (_entryMode == AuthEntryMode.onboardingAccess) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (errorMsg != null) ...[
            _buildErrorBanner(errorMsg),
            const SizedBox(height: 14),
          ],
          OnboardingAccessPanel(
            tokenController: _tokenController,
            onSubmitToken: _handleOnboardingTokenSubmit,
            onOpenBranchPortal: _openBranchPortal,
            onOpenOfficerPortal: _openOfficerPortal,
            onSwitchToSignIn: () {
              setState(() {
                _entryMode = AuthEntryMode.signIn;
                _localValidationError = null;
              });
            },
          ),
        ],
      );
    }

    // Default: Staff Sign-In
    final tokens = IcareSurfaceTokens.of(context);
    final String? wakeStatus =
        authState is AuthStateLoading ? authState.statusMessage : null;
    final bool canRetryLogin = errorMsg != null &&
        authState is AuthStateError &&
        _localValidationError == null &&
        !isLoading &&
        (errorMsg.toLowerCase().contains('retry') ||
            errorMsg.toLowerCase().contains('connect') ||
            errorMsg.toLowerCase().contains('server') ||
            errorMsg.toLowerCase().contains('internet') ||
            errorMsg.toLowerCase().contains('timed out') ||
            errorMsg.toLowerCase().contains('standby'));

    return AutofillGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_loginSuccessNotice != null) ...[
            _buildInfoCallout(
              icon: Icons.check_circle_outline_rounded,
              title: 'Password Updated',
              description: _loginSuccessNotice!,
            ),
            const SizedBox(height: 14),
          ],
          IcareAuthField(
            controller: _usernameController,
            focusNode: _usernameFocus,
            enabled: !isLoading,
            label: 'Username or Staff ID',
            hint: 'Enter your staff username',
            prefixIcon: Icons.person_outline_rounded,
            autofillHints: const [AutofillHints.username],
          ),
          const SizedBox(height: 14),
          IcareAuthField(
            controller: _passwordController,
            focusNode: _passwordFocus,
            enabled: !isLoading,
            label: 'Password',
            labelTrailing: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: isLoading
                  ? null
                  : () {
                      setState(() {
                        _forgotPasswordMode = true;
                        _forgotPasswordStep = 0;
                        _localValidationError = null;
                        _fpInfoMessage = null;
                        _loginSuccessNotice = null;
                        if (_fpIdentifierCtrl.text.trim().isEmpty &&
                            _usernameController.text.trim().isNotEmpty) {
                          _fpIdentifierCtrl.text =
                              _usernameController.text.trim();
                        }
                      });
                    },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Text(
                  'Forgot password?',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isLoading ? tokens.textLight : tokens.brandPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            hint: 'Enter your password',
            prefixIcon: Icons.lock_outline_rounded,
            obscureText: _obscurePassword,
            textInputAction: TextInputAction.done,
            autofillHints: const [AutofillHints.password],
            onSubmitted: (_) => _handleLogin(),
            suffixIcon: _visibilityButton(
              obscured: _obscurePassword,
              tooltip: _obscurePassword ? 'Show password' : 'Hide password',
              onPressed: () {
                setState(() => _obscurePassword = !_obscurePassword);
              },
            ),
          ),
          if (errorMsg != null) ...[
            const SizedBox(height: 14),
            _buildErrorBanner(
              errorMsg,
              onRetry: canRetryLogin ? _handleLogin : null,
            ),
          ],
          const SizedBox(height: 18),
          IcareTactilePrimaryButton(
            isLoading: isLoading,
            label: 'Sign In to Core Banking',
            loadingLabel: wakeStatus != null ? 'Waking server...' : 'Signing in...',
            onPressed: _handleLogin,
          ),
          if (wakeStatus != null) ...[
            const SizedBox(height: 12),
            _buildWakeStatusPill(wakeStatus),
          ],
        ],
      ),
    );
  }

  Widget _buildWakeStatusPill(String message) {
    final tokens = IcareSurfaceTokens.of(context);
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: tokens.brandSoftBg,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Icon(
              Icons.cloud_sync_outlined,
              size: 16,
              color: tokens.brandPrimary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                softWrap: true,
                style: TextStyle(
                  color: tokens.brandSoftText,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  height: 1.35,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _visibilityButton({
    required bool obscured,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    return IconButton(
      tooltip: tooltip,
      icon: Icon(
        obscured ? Icons.visibility_off_outlined : Icons.visibility_outlined,
        size: 18,
        color: tokens.textMuted,
      ),
      onPressed: onPressed,
    );
  }

  Widget _buildInfoCallout({
    required IconData icon,
    required String title,
    required String description,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.successBg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: tokens.successText),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  softWrap: true,
                  style: TextStyle(
                    color: tokens.successText,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  description,
                  softWrap: true,
                  style: TextStyle(
                    color: tokens.textSecondary,
                    fontSize: 12,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner(String message, {VoidCallback? onRetry}) {
    final tokens = IcareSurfaceTokens.of(context);
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: tokens.dangerBg,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(
              Icons.error_outline_rounded,
              color: tokens.dangerText,
              size: 18,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                softWrap: true,
                style: TextStyle(
                  color: tokens.dangerText,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  height: 1.35,
                ),
              ),
            ),
            if (onRetry != null) ...[
              const SizedBox(width: 8),
              TextButton(
                onPressed: onRetry,
                style: TextButton.styleFrom(
                  foregroundColor: tokens.dangerText,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text(
                  'Retry',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildTrustCaption() {
    final tokens = IcareSurfaceTokens.of(context);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(
          Icons.verified_user_outlined,
          size: 13.5,
          color: tokens.textMuted,
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            'ICARE Core Banking · Protected Staff Session',
            softWrap: true,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: tokens.textMuted,
              fontSize: 11,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}

class _BrandValueChip extends StatelessWidget {
  final String label;
  const _BrandValueChip(this.label);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
      ),
      child: Text(
        label,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
