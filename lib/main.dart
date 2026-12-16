import 'dart:async';
import 'dart:math';

import 'package:audioplayers/audioplayers.dart';
import 'package:clock/clock.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  runApp(const TapTideApp());
}

class TapTideApp extends StatelessWidget {
  const TapTideApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Tap Tide',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0077B6),
          brightness: Brightness.light,
        ),
        textTheme: GoogleFonts.poppinsTextTheme(),
        scaffoldBackgroundColor: const Color(0xFFF8F9FA),
        useMaterial3: true,
      ),
      home: const TapTideHomePage(),
    );
  }
}

class TapTideHomePage extends StatefulWidget {
  const TapTideHomePage({super.key});

  @override
  State<TapTideHomePage> createState() => _TapTideHomePageState();
}

class _TapTideHomePageState extends State<TapTideHomePage>
    with WidgetsBindingObserver {
  static const int boardSize = 9;
  static const int roundTimeSeconds = 20;

  static const String highScoreKey = 'tap_tide_high_score';
  static const String soundEnabledKey = 'tap_tide_sound_enabled';
  static const String hapticsEnabledKey = 'tap_tide_haptics_enabled';

  static const Duration restartCooldown = Duration(milliseconds: 450);

  final Random _random = Random();

  late List<int> numbers;

  int nextExpected = 1;
  int score = 0;
  int highScore = 0;
  int combo = 0;
  int bestCombo = 0;
  int wavesCleared = 0;
  int timeLeft = roundTimeSeconds;

  bool soundEnabled = true;
  bool hapticsEnabled = true;

  bool gameOver = false;
  bool gameStarted = false;
  bool isCountingDown = false;
  bool isPaused = false;

  bool _isStartingGame = false;
  bool _isShowingGameOverSheet = false;
  bool _isProcessingTap = false;
  bool _isConfirmingEndGame = false;

  int _roundToken = 0;
  DateTime? _lastRestartAt;

  String statusMessage = 'Tap start to begin';
  FeedbackBubble? feedbackBubble;
  int? countdownValue;

  bool _appIsActive = true;
  Timer? _countdownTimer;
  Completer<bool>? _countdownWait;
  Timer? _timer;
  DateTime? _tickStartedAt;
  Duration _nextTickDelay = const Duration(seconds: 1);
  Timer? _feedbackTimer;
  bool _audioReady = false;

  AudioPool? _tapCorrectPool;
  AudioPool? _countdownTickPool;
  AudioPool? _comboPool;
  AudioPool? _waveCompletePool;
  AudioPool? _failPool;
  AudioPool? _goPool;
  final Set<StopFunction> _activeSoundStops = <StopFunction>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _appIsActive = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    numbers = List.generate(boardSize, (index) => index + 1)..shuffle(_random);
    _loadPreferences();
    _initAudio();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancelCountdownWait();
    _timer?.cancel();
    _feedbackTimer?.cancel();
    unawaited(_stopAllAudio());
    unawaited(_tapCorrectPool?.dispose());
    unawaited(_countdownTickPool?.dispose());
    unawaited(_comboPool?.dispose());
    unawaited(_waveCompletePool?.dispose());
    unawaited(_failPool?.dispose());
    unawaited(_goPool?.dispose());
    super.dispose();
  }

  Future<void> _initAudio() async {
    try {
      _tapCorrectPool = await AudioPool.create(
        source: AssetSource('audio/sfx/tap_correct.wav'),
        maxPlayers: 6,
        playerMode: PlayerMode.lowLatency,
      );

      _countdownTickPool = await AudioPool.create(
        source: AssetSource('audio/sfx/countdown_tick.wav'),
        maxPlayers: 3,
        playerMode: PlayerMode.lowLatency,
      );

      _comboPool = await AudioPool.create(
        source: AssetSource('audio/sfx/combo.wav'),
        maxPlayers: 4,
        playerMode: PlayerMode.lowLatency,
      );

      _waveCompletePool = await AudioPool.create(
        source: AssetSource('audio/sfx/wave_complete.wav'),
        maxPlayers: 3,
        playerMode: PlayerMode.lowLatency,
      );

      _failPool = await AudioPool.create(
        source: AssetSource('audio/sfx/fail.wav'),
        maxPlayers: 2,
        playerMode: PlayerMode.lowLatency,
      );

      _goPool = await AudioPool.create(
        source: AssetSource('audio/sfx/go.wav'),
        maxPlayers: 3,
        playerMode: PlayerMode.lowLatency,
      );

      _audioReady = true;
    } catch (_) {
      _audioReady = false;
    }
  }

  Future<void> _loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;

    setState(() {
      highScore = prefs.getInt(highScoreKey) ?? 0;
      soundEnabled = prefs.getBool(soundEnabledKey) ?? true;
      hapticsEnabled = prefs.getBool(hapticsEnabledKey) ?? true;
    });
  }

  Future<void> _setSoundEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(soundEnabledKey, value);
    if (!mounted) return;
    setState(() => soundEnabled = value);
  }

  Future<void> _setHapticsEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(hapticsEnabledKey, value);
    if (!mounted) return;
    setState(() => hapticsEnabled = value);
  }

  Future<void> _saveHighScoreIfNeeded() async {
    if (score <= highScore) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(highScoreKey, score);
    if (!mounted) return;
    setState(() => highScore = score);
  }

  bool _canRestartNow() {
    final now = DateTime.now();
    if (_lastRestartAt == null) {
      _lastRestartAt = now;
      return true;
    }

    if (now.difference(_lastRestartAt!) < restartCooldown) {
      return false;
    }

    _lastRestartAt = now;
    return true;
  }

  Future<void> _stopAllAudio() async {
    final stops = List<StopFunction>.of(_activeSoundStops);
    _activeSoundStops.clear();

    await Future.wait<void>(
      stops.map((stop) async {
        try {
          await stop();
        } catch (_) {
          // Audio cleanup should never block gameplay recovery.
        }
      }),
    );
  }

  void _playPooledSound(
    AudioPool? pool, {
    required double volume,
    Duration cleanupAfter = const Duration(milliseconds: 900),
  }) {
    if (!soundEnabled || !_audioReady || pool == null) return;

    unawaited(() async {
      StopFunction? stop;

      try {
        stop = await pool.start(volume: volume);
        _activeSoundStops.add(stop);
      } catch (_) {
        return;
      }

      await Future.delayed(cleanupAfter);

      if (!_activeSoundStops.remove(stop)) return;

      try {
        await stop();
      } catch (_) {
        // Best-effort cleanup only.
      }
    }());
  }

  void _playTapCorrectSound() {
    _playPooledSound(_tapCorrectPool, volume: 0.72);
  }

  void _playCountdownTickSound() {
    _playPooledSound(
      _countdownTickPool,
      volume: 0.78,
      cleanupAfter: const Duration(milliseconds: 700),
    );
  }

  void _playComboSound() {
    _playPooledSound(_comboPool, volume: 0.88);
  }

  void _playWaveCompleteSound() {
    _playPooledSound(
      _waveCompletePool,
      volume: 0.95,
      cleanupAfter: const Duration(milliseconds: 1200),
    );
  }

  void _playFailSound() {
    _playPooledSound(_failPool, volume: 0.80);
  }

  void _playGoSound() {
    _playPooledSound(_goPool, volume: 0.95);
  }

  void _playCorrectFeedback() {
    _playTapCorrectSound();
    if (hapticsEnabled) {
      unawaited(HapticFeedback.selectionClick());
    }
  }

  void _playComboFeedback() {
    _playComboSound();
    if (hapticsEnabled) {
      unawaited(HapticFeedback.lightImpact());
    }
  }

  void _playWaveCompleteFeedback() {
    _playWaveCompleteSound();
    if (hapticsEnabled) {
      unawaited(HapticFeedback.mediumImpact());
    }
  }

  void _playGameOverFeedback() {
    _playFailSound();
    if (hapticsEnabled) {
      unawaited(HapticFeedback.heavyImpact());
    }
  }

  Future<void> _beginCountdownAndStart({bool bypassCooldown = false}) async {
    if (_isStartingGame || !_appIsActive) return;
    if (!bypassCooldown && !_canRestartNow()) return;

    _isStartingGame = true;
    _isProcessingTap = false;
    final int myRound = ++_roundToken;

    try {
      _timer?.cancel();
      _nextTickDelay = const Duration(seconds: 1);
      await _stopAllAudio();

      if (!mounted || myRound != _roundToken || !_appIsActive) return;

      setState(() {
        numbers = List.generate(boardSize, (index) => index + 1)
          ..shuffle(_random);
        nextExpected = 1;
        score = 0;
        combo = 0;
        bestCombo = 0;
        wavesCleared = 0;
        timeLeft = roundTimeSeconds;
        gameOver = false;
        gameStarted = false;
        isCountingDown = true;
        isPaused = false;
        statusMessage = 'Get ready';
        feedbackBubble = null;
        countdownValue = 3;
      });

      for (int i = 3; i >= 1; i--) {
        if (!mounted || myRound != _roundToken) return;

        setState(() => countdownValue = i);
        _playCountdownTickSound();
        if (!await _waitForCountdownTick()) return;
      }

      if (!mounted || myRound != _roundToken || !_appIsActive) return;

      setState(() {
        countdownValue = null;
        isCountingDown = false;
        gameStarted = true;
        gameOver = false;
        statusMessage = 'Go! Tap 1';
      });

      _showFeedback(
        const FeedbackBubble(
          title: 'GO!',
          subtitle: 'Catch the wave',
          backgroundColor: Color(0xFFE0F7EC),
          borderColor: Color(0xFF2DC653),
          textColor: Color(0xFF123524),
        ),
      );

      _playGoSound();
      if (hapticsEnabled) {
        unawaited(HapticFeedback.mediumImpact());
      }

      _startTimer(myRound);
    } finally {
      if (mounted && myRound == _roundToken) {
        _isStartingGame = false;
      }
    }
  }

  Future<bool> _waitForCountdownTick() {
    final wait = Completer<bool>();
    _countdownWait = wait;
    _countdownTimer = Timer(const Duration(seconds: 1), () {
      _countdownWait = null;
      _countdownTimer = null;
      wait.complete(true);
    });
    return wait.future;
  }

  void _cancelCountdownWait() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    final wait = _countdownWait;
    _countdownWait = null;
    if (wait != null && !wait.isCompleted) wait.complete(false);
  }

  void _startTimer(int myRound) {
    _timer?.cancel();

    _tickStartedAt = clock.now();
    _timer = Timer(_nextTickDelay, () {
      if (!mounted ||
          myRound != _roundToken ||
          gameOver ||
          !gameStarted ||
          isCountingDown ||
          isPaused) {
        return;
      }

      _nextTickDelay = const Duration(seconds: 1);
      if (timeLeft <= 1) {
        setState(() => timeLeft = 0);
        unawaited(_endGame('Wave crashed! Time’s up.'));
      } else {
        setState(() => timeLeft--);
        _startTimer(myRound);
      }
    });
  }

  Future<void> _endGame(String reason, {bool endedByPlayer = false}) async {
    if (_isShowingGameOverSheet || gameOver) return;

    _isShowingGameOverSheet = true;
    _isProcessingTap = false;
    _timer?.cancel();
    _roundToken++;

    final bool isNewBest = score > highScore;

    if (!mounted) {
      _isShowingGameOverSheet = false;
      return;
    }

    setState(() {
      gameOver = true;
      gameStarted = false;
      isCountingDown = false;
      isPaused = false;
      statusMessage = reason;
      countdownValue = null;
      feedbackBubble = null;
    });

    await _saveHighScoreIfNeeded();
    if (!endedByPlayer) _playGameOverFeedback();

    if (!mounted) {
      _isShowingGameOverSheet = false;
      return;
    }

    final bool? playAgain = await showModalBottomSheet<bool>(
      context: context,
      isDismissible: false,
      enableDrag: false,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return Container(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 56,
                  height: 6,
                  decoration: BoxDecoration(
                    color: Colors.black12,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  endedByPlayer ? 'Round Complete' : 'Wave Crashed!',
                  style: const TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF1B263B),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  reason,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 15,
                    color: Colors.black54,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 18),
                if (isNewBest)
                  Container(
                    margin: const EdgeInsets.only(bottom: 16),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF6D6),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: const Color(0xFFFFD60A),
                        width: 2,
                      ),
                    ),
                    child: const Text(
                      'New Best!',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF1B263B),
                      ),
                    ),
                  ),
                Row(
                  children: [
                    Expanded(
                      child: _StatCard(
                        label: 'Score',
                        value: '$score',
                        valueColor: const Color(0xFF0077B6),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _StatCard(
                        label: 'Best',
                        value: '$highScore',
                        valueColor: const Color(0xFFFF6B35),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _StatCard(
                        label: 'Waves',
                        value: '$wavesCleared',
                        valueColor: const Color(0xFF2DC653),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _StatCard(
                        label: 'Best Combo',
                        value: 'x$bestCombo',
                        valueColor: const Color(0xFF1B263B),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).pop(true),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF0077B6),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                    ),
                    child: const Text(
                      'Play Again',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
                if (endedByPlayer)
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: const Text('Done'),
                  ),
              ],
            ),
          ),
        );
      },
    );

    if (!mounted) {
      _isShowingGameOverSheet = false;
      return;
    }

    setState(() {
      _isShowingGameOverSheet = false;
    });

    if (playAgain == true) {
      await _beginCountdownAndStart(bypassCooldown: true);
    }
  }

  void _reshuffleBoard() {
    if (!mounted) return;
    setState(() => numbers.shuffle(_random));
  }

  void _showFeedback(FeedbackBubble bubble) {
    if (!mounted) return;

    _feedbackTimer?.cancel();
    setState(() => feedbackBubble = bubble);

    _feedbackTimer = Timer(const Duration(milliseconds: 1100), () {
      if (!mounted) return;
      if (feedbackBubble == bubble) {
        setState(() => feedbackBubble = null);
      }
    });
  }

  Future<void> _handleTap(int value) async {
    if (gameOver ||
        !gameStarted ||
        isCountingDown ||
        isPaused ||
        _isStartingGame ||
        _isShowingGameOverSheet ||
        _isProcessingTap) {
      return;
    }

    _isProcessingTap = true;
    final int myRound = _roundToken;

    try {
      if (value != nextExpected) {
        if (!mounted || myRound != _roundToken) return;

        setState(() {
          combo = 0;
        });

        _showFeedback(
          const FeedbackBubble(
            title: 'Combo Lost',
            subtitle: 'Wrong tile',
            backgroundColor: Color(0xFFFFE4E4),
            borderColor: Color(0xFFE53935),
            textColor: Color(0xFF5C1A1A),
          ),
        );

        await _endGame('Wrong tile!');
        return;
      }

      int pointsEarned = 1;
      final int updatedCombo = combo + 1;

      if (updatedCombo >= 3) {
        pointsEarned += updatedCombo ~/ 3;
      }

      if (!mounted || myRound != _roundToken) return;

      setState(() {
        combo = updatedCombo;
        if (combo > bestCombo) {
          bestCombo = combo;
        }
        score += pointsEarned;
      });

      if (combo >= 3) {
        _playComboFeedback();
      } else {
        _playCorrectFeedback();
      }

      if (nextExpected == boardSize) {
        if (!mounted || myRound != _roundToken) return;

        setState(() {
          wavesCleared++;
          statusMessage = 'Wave complete!';
          nextExpected = 1;
          combo += 2;
          if (combo > bestCombo) {
            bestCombo = combo;
          }
          score += 5;
          timeLeft = min(timeLeft + 3, roundTimeSeconds);
          numbers = List.generate(boardSize, (index) => index + 1)
            ..shuffle(_random);
        });

        _showFeedback(
          const FeedbackBubble(
            title: 'Wave Complete!',
            subtitle: '+5 Bonus  ·  +3s',
            backgroundColor: Color(0xFFFFF6D6),
            borderColor: Color(0xFFFFD60A),
            textColor: Color(0xFF1B263B),
          ),
        );

        _playWaveCompleteFeedback();
      } else {
        if (!mounted || myRound != _roundToken) return;

        setState(() {
          nextExpected++;
          statusMessage = 'Nice! Tap $nextExpected';
        });

        if (combo >= 2) {
          _showFeedback(
            FeedbackBubble(
              title: 'Combo x$combo',
              subtitle: '+$pointsEarned points',
              backgroundColor: combo >= 5
                  ? const Color(0xFFE0F7EC)
                  : const Color(0xFFEAF4FF),
              borderColor: combo >= 5
                  ? const Color(0xFF2DC653)
                  : const Color(0xFF0077B6),
              textColor: const Color(0xFF1B263B),
            ),
          );
        } else {
          _showFeedback(
            FeedbackBubble(
              title: '+$pointsEarned',
              subtitle: 'Good tap',
              backgroundColor: const Color(0xFFEAF4FF),
              borderColor: const Color(0xFF0077B6),
              textColor: const Color(0xFF1B263B),
            ),
          );
        }

        _reshuffleBoard();
      }
    } finally {
      if (myRound == _roundToken) {
        _isProcessingTap = false;
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appIsActive = state == AppLifecycleState.resumed;
    if (!_appIsActive && _isStartingGame) {
      // Invalidate both the countdown and any start waiting for audio cleanup.
      _roundToken++;
      _lastRestartAt = null;
      _cancelCountdownWait();
      setState(() {
        _isStartingGame = false;
        isCountingDown = false;
        gameStarted = false;
        isPaused = false;
        countdownValue = null;
        feedbackBubble = null;
        timeLeft = roundTimeSeconds;
        statusMessage = 'Countdown interrupted. Tap Start Game when ready.';
      });
      unawaited(_stopAllAudio());
    } else if (!_appIsActive && gameStarted && !isPaused) {
      _togglePause();
    }
  }

  void _togglePause() {
    if (!gameStarted || gameOver || isCountingDown) return;

    if (!isPaused) {
      _timer?.cancel();
      // Preserve the unfinished tick across repeated pauses.
      final elapsed = clock.now().difference(_tickStartedAt!);
      final remaining = _nextTickDelay - elapsed;
      _nextTickDelay = remaining.isNegative ? Duration.zero : remaining;
    }

    setState(() {
      isPaused = !isPaused;
      statusMessage = isPaused
          ? 'Game paused'
          : 'Back in the wave! Tap $nextExpected';
    });

    if (!isPaused) {
      _startTimer(_roundToken);
      _showFeedback(
        const FeedbackBubble(
          title: 'Resume!',
          subtitle: 'Catch the rhythm',
          backgroundColor: Color(0xFFEAF4FF),
          borderColor: Color(0xFF0077B6),
          textColor: Color(0xFF1B263B),
        ),
      );
    }
  }

  Future<void> _confirmEndGame() async {
    if (!gameStarted || gameOver || isCountingDown || _isConfirmingEndGame) {
      return;
    }
    _isConfirmingEndGame = true;
    final myRound = _roundToken;
    final wasPaused = isPaused;
    if (!isPaused) _togglePause();

    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('End this game?'),
          content: const Text('Finish this round and view your score?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Keep Playing'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('End Game'),
            ),
          ],
        ),
      );
      if (!mounted || myRound != _roundToken || gameOver) return;
      if (confirmed == true) {
        await _endGame('You ended the round.', endedByPlayer: true);
      } else if (!wasPaused && _appIsActive && isPaused) {
        _togglePause();
      }
    } finally {
      _isConfirmingEndGame = false;
    }
  }

  void _openSettings() {
    if (gameStarted && !isPaused) _togglePause();
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      backgroundColor: Colors.white,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            Future<void> updateSound(bool value) async {
              await _setSoundEnabled(value);
              if (context.mounted) {
                setModalState(() {});
              }
            }

            Future<void> updateHaptics(bool value) async {
              await _setHapticsEnabled(value);
              if (context.mounted) {
                setModalState(() {});
              }
            }

            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'Settings',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF1B263B),
                      ),
                    ),
                    const SizedBox(height: 12),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Sound Effects',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: const Text('Custom Tap Tide audio'),
                      value: soundEnabled,
                      onChanged: updateSound,
                    ),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Vibration / Haptics',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: const Text(
                        'Touch feedback for taps and misses',
                      ),
                      value: hapticsEnabled,
                      onChanged: updateHaptics,
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Color _tileColor(int value) {
    if (!gameStarted && !isCountingDown) {
      return const Color(0xFF0077B6);
    }
    if (value < nextExpected && gameStarted) {
      return const Color(0xFF2DC653);
    }
    if (value == nextExpected && gameStarted) {
      return const Color(0xFFFF6B35);
    }
    return const Color(0xFF0077B6);
  }

  double _tileScale(int value) {
    if (gameStarted && value == nextExpected) {
      return 1.04;
    }
    return 1.0;
  }

  List<BoxShadow> _tileShadow(int value) {
    if (gameStarted && value == nextExpected) {
      return const [
        BoxShadow(
          color: Color(0x55FF6B35),
          blurRadius: 16,
          spreadRadius: 2,
          offset: Offset(0, 6),
        ),
      ];
    }

    return const [
      BoxShadow(color: Colors.black12, blurRadius: 8, offset: Offset(0, 4)),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final bool disableStartButton =
        isCountingDown || _isStartingGame || _isShowingGameOverSheet;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Tap Tide'),
        centerTitle: true,
        backgroundColor: const Color(0xFF0077B6),
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: isPaused ? 'Resume game' : 'Pause game',
            onPressed: gameStarted && !gameOver ? _togglePause : null,
            icon: Icon(
              isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
            ),
          ),
          IconButton(
            tooltip: 'Settings',
            onPressed: isCountingDown ? null : _openSettings,
            icon: const Icon(Icons.settings_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  _TopPanel(
                    score: score,
                    highScore: highScore,
                    combo: combo,
                    nextExpected: nextExpected,
                    timeLeft: timeLeft,
                    statusMessage: statusMessage,
                    gameStarted: gameStarted,
                    isCountingDown: isCountingDown,
                    wavesCleared: wavesCleared,
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: -26,
                    child: Center(
                      child: IgnorePointer(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 250),
                          transitionBuilder: (child, animation) {
                            return SlideTransition(
                              position: Tween<Offset>(
                                begin: const Offset(0, -0.25),
                                end: Offset.zero,
                              ).animate(animation),
                              child: FadeTransition(
                                opacity: animation,
                                child: child,
                              ),
                            );
                          },
                          child: feedbackBubble == null
                              ? const SizedBox(key: ValueKey('empty-bubble'))
                              : _FeedbackBubbleWidget(
                                  key: ValueKey(
                                    '${feedbackBubble!.title}-${feedbackBubble!.subtitle}',
                                  ),
                                  bubble: feedbackBubble!,
                                ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 38),
              Expanded(
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    GridView.builder(
                      itemCount: numbers.length,
                      physics: const NeverScrollableScrollPhysics(),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            crossAxisSpacing: 12,
                            mainAxisSpacing: 12,
                          ),
                      itemBuilder: (context, index) {
                        final value = numbers[index];
                        final isTapped = gameStarted && value < nextExpected;

                        return GestureDetector(
                          onTap: () => _handleTap(value),
                          child: AnimatedScale(
                            scale: _tileScale(value),
                            duration: const Duration(milliseconds: 180),
                            curve: Curves.easeInOut,
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 180),
                              curve: Curves.easeInOut,
                              decoration: BoxDecoration(
                                color: _tileColor(value),
                                borderRadius: BorderRadius.circular(20),
                                boxShadow: _tileShadow(value),
                                border: value == nextExpected && gameStarted
                                    ? Border.all(
                                        color: const Color(0xFFFFD60A),
                                        width: 3,
                                      )
                                    : null,
                              ),
                              child: Center(
                                child: AnimatedOpacity(
                                  opacity: isTapped ? 0.35 : 1,
                                  duration: const Duration(milliseconds: 150),
                                  child: Text(
                                    '$value',
                                    style: const TextStyle(
                                      fontSize: 32,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                    if (isCountingDown && countdownValue != null)
                      Container(
                        width: 140,
                        height: 140,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.92),
                          shape: BoxShape.circle,
                          boxShadow: const [
                            BoxShadow(
                              color: Colors.black12,
                              blurRadius: 16,
                              offset: Offset(0, 6),
                            ),
                          ],
                        ),
                        child: Center(
                          child: Text(
                            '$countdownValue',
                            style: const TextStyle(
                              fontSize: 64,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF0077B6),
                            ),
                          ),
                        ),
                      ),
                    if (isPaused)
                      Container(
                        color: Colors.black.withValues(alpha: 0.35),
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 28,
                              vertical: 22,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(24),
                              boxShadow: const [
                                BoxShadow(
                                  color: Colors.black12,
                                  blurRadius: 16,
                                  offset: Offset(0, 6),
                                ),
                              ],
                            ),
                            child: const Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.pause_circle_filled_rounded,
                                  size: 64,
                                  color: Color(0xFF0077B6),
                                ),
                                SizedBox(height: 10),
                                Text(
                                  'Paused',
                                  style: TextStyle(
                                    fontSize: 28,
                                    fontWeight: FontWeight.w800,
                                    color: Color(0xFF1B263B),
                                  ),
                                ),
                                SizedBox(height: 6),
                                Text(
                                  'Tap Resume Game to continue',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.black54,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: disableStartButton
                      ? null
                      : () {
                          if (isPaused) {
                            _togglePause();
                          } else {
                            _beginCountdownAndStart();
                          }
                        },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFFFD60A),
                    foregroundColor: const Color(0xFF1B263B),
                    disabledBackgroundColor: Colors.black12,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                  ),
                  child: Text(
                    isPaused
                        ? 'Resume Game'
                        : gameStarted
                        ? 'Restart Game'
                        : disableStartButton
                        ? 'Starting...'
                        : 'Start Game',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              if (gameStarted && !gameOver)
                TextButton.icon(
                  onPressed: _confirmEndGame,
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: const Text('End Game'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopPanel extends StatelessWidget {
  final int score;
  final int highScore;
  final int combo;
  final int nextExpected;
  final int timeLeft;
  final String statusMessage;
  final bool gameStarted;
  final bool isCountingDown;
  final int wavesCleared;

  const _TopPanel({
    required this.score,
    required this.highScore,
    required this.combo,
    required this.nextExpected,
    required this.timeLeft,
    required this.statusMessage,
    required this.gameStarted,
    required this.isCountingDown,
    required this.wavesCleared,
  });

  Color _comboColor() {
    if (combo >= 5) return const Color(0xFF2DC653);
    if (combo >= 2) return const Color(0xFFFF6B35);
    return const Color(0xFF0077B6);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [
          BoxShadow(
            color: Colors.black12,
            blurRadius: 10,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _InfoChip(label: 'Score', value: '$score'),
              _InfoChip(label: 'Best', value: '$highScore'),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _InfoChip(
                label: 'Next',
                value: gameStarted ? '$nextExpected' : '-',
              ),
              _InfoChip(label: 'Time', value: '${timeLeft}s'),
              _InfoChip(label: 'Wave', value: '$wavesCleared'),
              _InfoChip(
                label: 'Combo',
                value: '$combo',
                valueColor: _comboColor(),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _MiniWaveBadge(wavesCleared: wavesCleared),
          const SizedBox(height: 12),
          Text(
            isCountingDown ? 'Get ready...' : statusMessage,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: Color(0xFF1B263B),
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoChip extends StatelessWidget {
  final String label;
  final String value;
  final Color valueColor;

  const _InfoChip({
    required this.label,
    required this.value,
    this.valueColor = const Color(0xFF0077B6),
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 13,
            color: Colors.black54,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 4),
        AnimatedDefaultTextStyle(
          duration: const Duration(milliseconds: 180),
          style: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.bold,
            color: valueColor,
          ),
          child: Text(value),
        ),
      ],
    );
  }
}

class _MiniWaveBadge extends StatelessWidget {
  final int wavesCleared;

  const _MiniWaveBadge({required this.wavesCleared});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFEAF4FF),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: const Color(0xFF0077B6), width: 1.5),
      ),
      child: Text(
        'Waves Cleared: $wavesCleared',
        style: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: Color(0xFF1B263B),
        ),
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  final String label;
  final String value;
  final Color valueColor;

  const _StatCard({
    required this.label,
    required this.value,
    required this.valueColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFF8F9FA),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.black12),
      ),
      child: Column(
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Colors.black54,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            value,
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w800,
              color: valueColor,
            ),
          ),
        ],
      ),
    );
  }
}

class FeedbackBubble {
  final String title;
  final String subtitle;
  final Color backgroundColor;
  final Color borderColor;
  final Color textColor;

  const FeedbackBubble({
    required this.title,
    required this.subtitle,
    required this.backgroundColor,
    required this.borderColor,
    required this.textColor,
  });
}

class _FeedbackBubbleWidget extends StatelessWidget {
  final FeedbackBubble bubble;

  const _FeedbackBubbleWidget({super.key, required this.bubble});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Container(
        constraints: const BoxConstraints(minWidth: 140, maxWidth: 240),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        decoration: BoxDecoration(
          color: bubble.backgroundColor,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: bubble.borderColor, width: 2),
          boxShadow: const [
            BoxShadow(
              color: Colors.black12,
              blurRadius: 12,
              offset: Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              bubble.title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: bubble.textColor,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              bubble.subtitle,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: bubble.textColor.withValues(alpha: 0.8),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
