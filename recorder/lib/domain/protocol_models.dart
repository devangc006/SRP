import 'dart:convert';
import 'labels.dart';
import 'session_models.dart';

enum ProtocolSlotStatus {
  missing,
  partlyDone,
  done,
}

class ProtocolItem {
  final String id;
  final int order;
  final String title;
  final PhonePosition position;
  final String activityGroup; // 'still' or 'walking'
  final int fineOutside;
  final int fineInside;
  final HandCondition condition;
  final List<EnvironmentTag> requiredEnvironments;
  final List<EnvironmentTag> optionalEnvironments;
  final int targetUsableSec;
  final int countdownSec;
  final int tailTrimSec;
  final int autoStopUsableSec;
  final PostureTag defaultPosture;
  final WhichHand defaultHand;

  const ProtocolItem({
    required this.id,
    required this.order,
    required this.title,
    required this.position,
    required this.activityGroup,
    required this.fineOutside,
    required this.fineInside,
    required this.condition,
    required this.requiredEnvironments,
    this.optionalEnvironments = const [],
    this.targetUsableSec = 150,
    required this.countdownSec,
    required this.tailTrimSec,
    this.autoStopUsableSec = 150,
    this.defaultPosture = PostureTag.standing,
    this.defaultHand = WhichHand.right,
  });

  List<EnvironmentTag> get allEnvironments =>
      [...requiredEnvironments, ...optionalEnvironments];

  int fineCodeForEnvironment(EnvironmentTag env) =>
      env == EnvironmentTag.indoor ? fineInside : fineOutside;

  Map<String, dynamic> toJson() => {
        'id': id,
        'order': order,
        'title': title,
        'position': position.folderPrefix,
        'activityGroup': activityGroup,
        'fineOutside': fineOutside,
        'fineInside': fineInside,
        'condition': condition.id,
        'requiredEnvironments': requiredEnvironments.map((e) => e.id).toList(),
        'optionalEnvironments': optionalEnvironments.map((e) => e.id).toList(),
        'targetUsableSec': targetUsableSec,
        'countdownSec': countdownSec,
        'tailTrimSec': tailTrimSec,
        'autoStopUsableSec': autoStopUsableSec,
        'defaultPosture': defaultPosture.id,
        'defaultHand': defaultHand.id,
      };

  factory ProtocolItem.fromJson(Map<String, dynamic> json) {
    final pos = PhonePosition.fromString(json['position'] as String? ?? 'Hand');
    return ProtocolItem(
      id: json['id'] as String,
      order: (json['order'] as num?)?.toInt() ?? 1,
      title: json['title'] as String? ?? '',
      position: pos,
      activityGroup: json['activityGroup'] as String? ?? 'still',
      fineOutside: (json['fineOutside'] as num?)?.toInt() ?? 1,
      fineInside: (json['fineInside'] as num?)?.toInt() ?? 2,
      condition: HandCondition.fromId(json['condition'] as String?) ??
          HandCondition.heldStable,
      requiredEnvironments: ((json['requiredEnvironments'] as List<dynamic>?) ?? [])
          .map((e) => EnvironmentTag.fromId(e.toString()))
          .toList(),
      optionalEnvironments: ((json['optionalEnvironments'] as List<dynamic>?) ?? [])
          .map((e) => EnvironmentTag.fromId(e.toString()))
          .toList(),
      targetUsableSec: (json['targetUsableSec'] as num?)?.toInt() ?? 150,
      countdownSec: (json['countdownSec'] as num?)?.toInt() ?? pos.defaultCountdownSec,
      tailTrimSec: (json['tailTrimSec'] as num?)?.toInt() ?? pos.defaultTailTrimSec,
      autoStopUsableSec: (json['autoStopUsableSec'] as num?)?.toInt() ?? 150,
      defaultPosture: PostureTag.fromId(json['defaultPosture'] as String?),
      defaultHand: WhichHand.fromId(json['defaultHand'] as String?),
    );
  }
}

class RecordingProtocol {
  final int version;
  final List<ProtocolItem> items;

  const RecordingProtocol({
    this.version = 1,
    required this.items,
  });

  Map<String, dynamic> toJson() => {
        'version': version,
        'items': items.map((i) => i.toJson()).toList(),
      };

  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());

  factory RecordingProtocol.fromJson(Map<String, dynamic> json) {
    return RecordingProtocol(
      version: (json['version'] as num?)?.toInt() ?? 1,
      items: ((json['items'] as List<dynamic>?) ?? [])
          .map((e) => ProtocolItem.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  static RecordingProtocol defaultProtocol() {
    return const RecordingProtocol(
      version: 1,
      items: [
        ProtocolItem(
          id: 'p1_hand_still_stable',
          order: 1,
          title: 'Hand • Still • Held stable',
          position: PhonePosition.hand,
          activityGroup: 'still',
          fineOutside: 1,
          fineInside: 2,
          condition: HandCondition.heldStable,
          requiredEnvironments: [EnvironmentTag.indoor, EnvironmentTag.outdoor],
          countdownSec: 10,
          tailTrimSec: 5,
          defaultPosture: PostureTag.standing,
          defaultHand: WhichHand.right,
        ),
        ProtocolItem(
          id: 'p2_hand_still_shaking',
          order: 2,
          title: 'Hand • Still • Natural hand shaking',
          position: PhonePosition.hand,
          activityGroup: 'still',
          fineOutside: 1,
          fineInside: 2,
          condition: HandCondition.naturalHandShaking,
          requiredEnvironments: [EnvironmentTag.indoor, EnvironmentTag.outdoor],
          countdownSec: 10,
          tailTrimSec: 5,
          defaultPosture: PostureTag.standing,
          defaultHand: WhichHand.right,
        ),
        ProtocolItem(
          id: 'p3_hand_still_orientation',
          order: 3,
          title: 'Hand • Still • Changing orientation',
          position: PhonePosition.hand,
          activityGroup: 'still',
          fineOutside: 1,
          fineInside: 2,
          condition: HandCondition.changingOrientation,
          requiredEnvironments: [EnvironmentTag.indoor, EnvironmentTag.outdoor],
          countdownSec: 10,
          tailTrimSec: 5,
          defaultPosture: PostureTag.standing,
          defaultHand: WhichHand.right,
        ),
        ProtocolItem(
          id: 'p4_hand_still_wrist',
          order: 4,
          title: 'Hand • Still • Wrist movement',
          position: PhonePosition.hand,
          activityGroup: 'still',
          fineOutside: 1,
          fineInside: 2,
          condition: HandCondition.wristMovement,
          requiredEnvironments: [EnvironmentTag.indoor, EnvironmentTag.outdoor],
          countdownSec: 10,
          tailTrimSec: 5,
          defaultPosture: PostureTag.standing,
          defaultHand: WhichHand.right,
        ),
        ProtocolItem(
          id: 'p5_hand_still_reading',
          order: 5,
          title: 'Hand • Still • Reading, typing or swiping',
          position: PhonePosition.hand,
          activityGroup: 'still',
          fineOutside: 1,
          fineInside: 2,
          condition: HandCondition.readingTypingSwiping,
          requiredEnvironments: [EnvironmentTag.indoor, EnvironmentTag.outdoor],
          countdownSec: 10,
          tailTrimSec: 5,
          defaultPosture: PostureTag.standing,
          defaultHand: WhichHand.both,
        ),
        ProtocolItem(
          id: 'p6_hand_walk_swing',
          order: 6,
          title: 'Hand • Walking • Normal arm swing',
          position: PhonePosition.hand,
          activityGroup: 'walking',
          fineOutside: 5,
          fineInside: 6,
          condition: HandCondition.normalArmSwing,
          requiredEnvironments: [EnvironmentTag.outdoor],
          optionalEnvironments: [EnvironmentTag.indoor],
          countdownSec: 10,
          tailTrimSec: 5,
          defaultPosture: PostureTag.standing,
          defaultHand: WhichHand.right,
        ),
        ProtocolItem(
          id: 'p7_hips_still_stable',
          order: 7,
          title: 'Hips • Still • Held stable (in pocket)',
          position: PhonePosition.hips,
          activityGroup: 'still',
          fineOutside: 1,
          fineInside: 2,
          condition: HandCondition.heldStable,
          requiredEnvironments: [EnvironmentTag.indoor, EnvironmentTag.outdoor],
          countdownSec: 15,
          tailTrimSec: 10,
          defaultPosture: PostureTag.standing,
          defaultHand: WhichHand.notApplicable,
        ),
        ProtocolItem(
          id: 'p8_hips_walk_normal',
          order: 8,
          title: 'Hips • Walking • Normal',
          position: PhonePosition.hips,
          activityGroup: 'walking',
          fineOutside: 5,
          fineInside: 6,
          condition: HandCondition.normalArmSwing,
          requiredEnvironments: [EnvironmentTag.outdoor],
          optionalEnvironments: [EnvironmentTag.indoor],
          countdownSec: 15,
          tailTrimSec: 10,
          defaultPosture: PostureTag.standing,
          defaultHand: WhichHand.notApplicable,
        ),
      ],
    );
  }
}

class ProtocolSlotProgress {
  final ProtocolItem item;
  final EnvironmentTag environment;
  final bool isOptional;
  final double usableSeconds;
  final int sessionCount;

  const ProtocolSlotProgress({
    required this.item,
    required this.environment,
    required this.isOptional,
    required this.usableSeconds,
    required this.sessionCount,
  });

  ProtocolSlotStatus get status {
    if (usableSeconds <= 0.0) return ProtocolSlotStatus.missing;
    if (usableSeconds >= item.targetUsableSec) return ProtocolSlotStatus.done;
    return ProtocolSlotStatus.partlyDone;
  }
}

class ProtocolProgressSummary {
  final List<ProtocolSlotProgress> slots;
  final int requiredTotal;
  final int requiredDone;
  final double totalUsableSeconds;

  const ProtocolProgressSummary({
    required this.slots,
    required this.requiredTotal,
    required this.requiredDone,
    required this.totalUsableSeconds,
  });

  ProtocolSlotProgress? nextUnfinishedSlot({PhonePosition? preferPosition}) {
    final unfinished = slots
        .where((s) => !s.isOptional && s.status != ProtocolSlotStatus.done)
        .toList();
    if (unfinished.isEmpty) return null;
    if (preferPosition != null) {
      final matching =
          unfinished.where((s) => s.item.position == preferPosition);
      if (matching.isNotEmpty) return matching.first;
    }
    return unfinished.first;
  }
}

class ProtocolProgressCalculator {
  static ProtocolProgressSummary compute({
    required RecordingProtocol protocol,
    required List<SessionSummary> sessions,
    int? participantIdFilter,
    String? purposeFilter, // null = all, 'training', 'final_test'
  }) {
    final filtered = sessions.where((s) {
      if (!s.isExported) return false;
      if (participantIdFilter != null && s.participantId != participantIdFilter) {
        return false;
      }
      if (purposeFilter != null && s.purpose != purposeFilter) return false;
      return true;
    }).toList();

    final slots = <ProtocolSlotProgress>[];
    int requiredTotal = 0;
    int requiredDone = 0;
    double totalUsable = 0.0;

    for (final item in protocol.items) {
      for (final env in item.allEnvironments) {
        final isOpt = !item.requiredEnvironments.contains(env);
        final matching = filtered.where((s) {
          if (s.protocolItemId == item.id &&
              (s.environment == null || s.environment == env.id)) {
            return true;
          }
          // Also match legacy/manual sessions matching position, condition, env, and class
          final classUsable = s.usableSecondsPerClass[item.activityGroup] ?? 0.0;
          return s.protocolItemId == null &&
              s.position.toLowerCase() == item.position.folderPrefix.toLowerCase() &&
              s.handCondition == item.condition.id &&
              s.environment == env.id &&
              classUsable > 0;
        }).toList();

        double sec = 0.0;
        for (final m in matching) {
          sec += m.usableSecondsPerClass[item.activityGroup] ??
              m.usableSecondsTotal;
        }

        final slot = ProtocolSlotProgress(
          item: item,
          environment: env,
          isOptional: isOpt,
          usableSeconds: sec,
          sessionCount: matching.length,
        );
        slots.add(slot);
        totalUsable += sec;
        if (!isOpt) {
          requiredTotal++;
          if (slot.status == ProtocolSlotStatus.done) {
            requiredDone++;
          }
        }
      }
    }

    return ProtocolProgressSummary(
      slots: slots,
      requiredTotal: requiredTotal,
      requiredDone: requiredDone,
      totalUsableSeconds: totalUsable,
    );
  }
}
