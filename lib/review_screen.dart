import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';

import 'review_service.dart';

/// Offline-first Review & Feedback page for mBoard Pad (Warm Diary Studio theme).
/// Mirrors MSpot v1.5's clean UX with ONLY the single 2-minute cooldown timer.
class MBoardReviewScreen extends StatefulWidget {
  final Database? db;
  final String appVersion;
  final String deviceName;
  final bool Function() isGatewayOnline;
  final Future<int> Function() onSyncReviews;

  const MBoardReviewScreen({
    super.key,
    required this.db,
    required this.appVersion,
    required this.deviceName,
    required this.isGatewayOnline,
    required this.onSyncReviews,
  });

  @override
  State<MBoardReviewScreen> createState() => _MBoardReviewScreenState();
}

class _MBoardReviewScreenState extends State<MBoardReviewScreen> {
  static const _cooldownGuard = MBoardReviewCooldownGuard(
    cooldownDuration: Duration(seconds: 120),
  );

  static const List<String> _topics = [
    'Writing & Ink',
    'Zoom & Margins',
    'Sync & Offline',
    'PDF Export',
    'QR Pairing',
    'Other',
  ];

  final TextEditingController _msgCtrl = TextEditingController();
  int _selectedStars = 0;
  String _selectedTopic = 'Writing & Ink';
  bool _isSubmitting = false;
  bool _isSyncing = false;
  List<MBoardReviewEntry> _history = const [];
  DateTime? _lastSubmittedAt;
  Duration _remainingCooldown = Duration.zero;
  Timer? _cooldownTimer;

  @override
  void initState() {
    super.initState();
    _loadReviews();
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _msgCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadReviews() async {
    final items = await MBoardReviewLocalStore.listReviews(widget.db);
    final lastAt = await MBoardReviewLocalStore.lastSubmittedAt(widget.db);
    if (!mounted) return;
    setState(() {
      _history = items;
      _lastSubmittedAt = lastAt;
      _remainingCooldown = _cooldownGuard.remainingCooldown(lastSubmittedAt: lastAt);
    });
    _startTickerIfNeeded();
  }

  void _startTickerIfNeeded() {
    _cooldownTimer?.cancel();
    if (_remainingCooldown <= Duration.zero) return;
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      final left = _cooldownGuard.remainingCooldown(lastSubmittedAt: _lastSubmittedAt);
      setState(() => _remainingCooldown = left);
      if (left <= Duration.zero) timer.cancel();
    });
  }

  String _sentimentLabel(int stars) {
    switch (stars) {
      case 1:
        return 'Needs Urgent Fix';
      case 2:
        return 'Rough Edges';
      case 3:
        return 'Good, Room to Polish';
      case 4:
        return 'Great Diary Experience';
      case 5:
        return 'Loving mBoard!';
      default:
        return 'Tap a star to rate';
    }
  }

  Future<void> _submitReview() async {
    if (_isSubmitting) return;
    final check = _cooldownGuard.validate(
      rating: _selectedStars,
      message: _msgCtrl.text,
      lastSubmittedAt: _lastSubmittedAt,
    );
    if (!check.allowed) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(check.errorMessage ?? 'Unable to submit right now.'),
        ),
      );
      return;
    }
    final db = widget.db;
    if (db == null) return;

    setState(() => _isSubmitting = true);
    HapticFeedback.mediumImpact();
    try {
      await MBoardReviewLocalStore.saveReview(
        db: db,
        rating: _selectedStars,
        topic: _selectedTopic,
        message: _msgCtrl.text,
        appVersion: widget.appVersion,
        deviceName: widget.deviceName,
      );
      _msgCtrl.clear();
      if (mounted) FocusScope.of(context).unfocus();

      int synced = 0;
      if (widget.isGatewayOnline()) {
        synced = await widget.onSyncReviews();
      }
      await _loadReviews();
      if (!mounted) return;
      setState(() => _selectedStars = 0);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: const Color(0xFF059669),
          content: Text(
            synced > 0
                ? 'Feedback submitted & synced to mBoard Gateway!'
                : 'Feedback saved offline — auto-syncs to Gateway on Wi-Fi.',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<void> _manualSync() async {
    if (_isSyncing) return;
    setState(() => _isSyncing = true);
    try {
      final count = await widget.onSyncReviews();
      await _loadReviews();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(
            count > 0
                ? 'Synced $count review(s) to mBoard Gateway.'
                : (widget.isGatewayOnline()
                    ? 'All reviews are already synced.'
                    : 'Gateway offline — reviews stay queued safely.'),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _isSyncing = false);
    }
  }

  String _formatDate(DateTime dt) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '${months[dt.month - 1]} ${dt.day}, $hh:$mm';
  }

  @override
  Widget build(BuildContext context) {
    final unsynced = _history.where((r) => !r.synced).length;
    final inCooldown = _remainingCooldown > Duration.zero;
    final online = widget.isGatewayOnline();

    return Scaffold(
      backgroundColor: const Color(0xFFFAF6EE),
      appBar: AppBar(
        backgroundColor: const Color(0xFFFFFDF8),
        surfaceTintColor: Colors.transparent,
        foregroundColor: const Color(0xFF1B2432),
        elevation: 0.5,
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Review & Feedback',
              style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800),
            ),
            Text(
              'Syncs to mBoard Gateway DB',
              style: TextStyle(fontSize: 11, color: Color(0xFF64748B)),
            ),
          ],
        ),
        actions: [
          if (unsynced > 0 || online)
            IconButton(
              tooltip: 'Sync Reviews to Gateway',
              onPressed: _isSyncing ? null : _manualSync,
              icon: _isSyncing
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Badge(
                      isLabelVisible: unsynced > 0,
                      label: Text('$unsynced'),
                      child: Icon(
                        Icons.cloud_sync_rounded,
                        color: online ? const Color(0xFF059669) : const Color(0xFF94A3B8),
                      ),
                    ),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFFFFFDF8),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: const Color(0xFFE5DEC9)),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x0D1B2432),
                  blurRadius: 14,
                  offset: Offset(0, 4),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'How is mBoard Pad feeling?',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF1B2432),
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Spot something off while writing lectures? Rate and drop a quick note — saved offline and synced to Gateway.',
                  style: TextStyle(fontSize: 12.2, color: Color(0xFF64748B)),
                ),
                const SizedBox(height: 16),
                Center(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: List.generate(5, (idx) {
                      final starVal = idx + 1;
                      final active = starVal <= _selectedStars;
                      return GestureDetector(
                        onTap: () {
                          HapticFeedback.selectionClick();
                          setState(() => _selectedStars = starVal);
                        },
                        child: AnimatedScale(
                          scale: active ? 1.12 : 1.0,
                          duration: const Duration(milliseconds: 140),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Icon(
                              active ? Icons.star_rounded : Icons.star_outline_rounded,
                              size: 40,
                              color: active
                                  ? const Color(0xFFD97706)
                                  : const Color(0xFFCBD5E1),
                            ),
                          ),
                        ),
                      );
                    }),
                  ),
                ),
                const SizedBox(height: 6),
                Center(
                  child: Text(
                    _sentimentLabel(_selectedStars),
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFFB47A2A),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                const Text(
                  'Area',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF475569),
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: _topics.map((topic) {
                    final sel = _selectedTopic == topic;
                    return GestureDetector(
                      onTap: () => setState(() => _selectedTopic = topic),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                        decoration: BoxDecoration(
                          color: sel ? const Color(0xFF1B2432) : const Color(0xFFFAF6EE),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: sel ? const Color(0xFF1B2432) : const Color(0xFFD6CEC0),
                          ),
                        ),
                        child: Text(
                          topic,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: sel ? Colors.white : const Color(0xFF475569),
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _msgCtrl,
                  minLines: 3,
                  maxLines: 6,
                  maxLength: 800,
                  style: const TextStyle(color: Color(0xFF1B2432), fontSize: 13.5),
                  decoration: InputDecoration(
                    hintText: 'Share what feels great or what needs fixing...',
                    hintStyle: const TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
                    filled: true,
                    fillColor: const Color(0xFFFAF6EE),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Color(0xFFD6CEC0)),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Color(0xFFD6CEC0)),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Color(0xFFB47A2A), width: 1.4),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor:
                          inCooldown ? const Color(0xFF94A3B8) : const Color(0xFF1B2432),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(13),
                      ),
                    ),
                    onPressed: (_isSubmitting || inCooldown) ? null : _submitReview,
                    icon: _isSubmitting
                        ? const SizedBox(
                            width: 17,
                            height: 17,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : Icon(
                            inCooldown ? Icons.timer_outlined : Icons.send_rounded,
                            size: 18,
                          ),
                    label: Text(
                      inCooldown
                          ? 'Next review in ${MBoardReviewCooldownGuard.formatCooldown(_remainingCooldown)}'
                          : 'Submit Review',
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Text(
                'Your Submitted Reviews (${_history.length})',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF1B2432),
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: (online ? const Color(0xFF059669) : const Color(0xFFD97706))
                      .withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  online ? 'Gateway Online' : 'Offline Queue',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: online ? const Color(0xFF059669) : const Color(0xFFB45309),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_history.isEmpty)
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: const Color(0xFFFFFDF8),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFE5DEC9)),
              ),
              child: const Text(
                'No reviews submitted from this device yet.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: Color(0xFF64748B)),
              ),
            )
          else
            ..._history.map((r) => Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFFDF8),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFE5DEC9)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: List.generate(
                              5,
                              (i) => Icon(
                                i < r.rating ? Icons.star_rounded : Icons.star_outline_rounded,
                                size: 15,
                                color: i < r.rating
                                    ? const Color(0xFFD97706)
                                    : const Color(0xFFCBD5E1),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFFB47A2A).withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              r.topic,
                              style: const TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF92400E),
                              ),
                            ),
                          ),
                          const Spacer(),
                          Icon(
                            r.synced ? Icons.cloud_done_rounded : Icons.schedule_rounded,
                            size: 14,
                            color: r.synced
                                ? const Color(0xFF059669)
                                : const Color(0xFFD97706),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            r.synced ? 'Synced' : 'Queued',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: r.synced
                                  ? const Color(0xFF059669)
                                  : const Color(0xFFB45309),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        r.message,
                        style: const TextStyle(
                          fontSize: 13,
                          color: Color(0xFF1B2432),
                          height: 1.38,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '${_formatDate(r.createdAt)}${r.appVersion.isNotEmpty ? " • v${r.appVersion}" : ""}',
                        style: const TextStyle(fontSize: 10.5, color: Color(0xFF94A3B8)),
                      ),
                    ],
                  ),
                )),
        ],
      ),
    );
  }
}
