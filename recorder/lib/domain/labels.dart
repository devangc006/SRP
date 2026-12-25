enum PhonePosition {
  hand('Hand', 'Held in hand while using or swinging naturally'),
  bag('Bag', 'Inside backpack, sling bag, or handbag'),
  hips('Hips', 'Trouser front or back pocket'),
  torso('Torso', 'Chest pocket, shirt pocket, or chest strap');

  final String folderPrefix;
  final String hint;
  const PhonePosition(this.folderPrefix, this.hint);

  int get defaultCountdownSec => this == PhonePosition.hand ? 10 : 15;
  int get defaultTailTrimSec => this == PhonePosition.hand ? 5 : 10;

  static PhonePosition fromString(String value) {
    return PhonePosition.values.firstWhere(
      (e) => e.folderPrefix.toLowerCase() == value.toLowerCase(),
      orElse: () => PhonePosition.hips,
    );
  }
}

enum HandCondition {
  heldStable('held_stable', 'Held stable'),
  naturalHandShaking('natural_hand_shaking', 'Natural hand shaking'),
  changingOrientation('changing_orientation', 'Changing phone orientation'),
  wristMovement('wrist_movement', 'Wrist movement'),
  normalArmSwing('normal_arm_swing', 'Normal arm swing (for walking)'),
  readingTypingSwiping('reading_typing_swiping', 'Reading, typing or swiping'),
  other('other', 'Other');

  final String id;
  final String label;
  const HandCondition(this.id, this.label);

  static HandCondition? fromId(String? id) {
    if (id == null || id.isEmpty) return null;
    return HandCondition.values.cast<HandCondition?>().firstWhere(
          (e) => e?.id == id,
          orElse: () => null,
        );
  }
}

enum EnvironmentTag {
  indoor('indoor', 'Indoor'),
  outdoor('outdoor', 'Outdoor');

  final String id;
  final String label;
  const EnvironmentTag(this.id, this.label);

  static EnvironmentTag fromId(String? id) {
    return EnvironmentTag.values.firstWhere(
      (e) => e.id == id,
      orElse: () => EnvironmentTag.outdoor,
    );
  }
}

enum PostureTag {
  standing('standing', 'Standing'),
  sitting('sitting', 'Sitting');

  final String id;
  final String label;
  const PostureTag(this.id, this.label);

  static PostureTag fromId(String? id) {
    return PostureTag.values.firstWhere(
      (e) => e.id == id,
      orElse: () => PostureTag.standing,
    );
  }
}

enum WhichHand {
  left('left', 'Left'),
  right('right', 'Right'),
  both('both', 'Both'),
  notApplicable('not_applicable', 'Not applicable');

  final String id;
  final String label;
  const WhichHand(this.id, this.label);

  static WhichHand fromId(String? id) {
    return WhichHand.values.firstWhere(
      (e) => e.id == id,
      orElse: () => WhichHand.notApplicable,
    );
  }
}

enum RecordingPurpose {
  training('training', 'Training'),
  finalTest('final_test', 'Final test');

  final String id;
  final String label;
  const RecordingPurpose(this.id, this.label);

  static RecordingPurpose fromId(String? id) {
    return RecordingPurpose.values.firstWhere(
      (e) => e.id == id,
      orElse: () => RecordingPurpose.training,
    );
  }
}

enum TrainingClass {
  still('still', 'Still'),
  walking('walking', 'Walking'),
  vehicle('vehicle', 'Vehicle');

  final String id;
  final String label;
  const TrainingClass(this.id, this.label);

  static TrainingClass? fromCoarse(int coarse) {
    switch (coarse) {
      case 1:
        return TrainingClass.still;
      case 2:
        return TrainingClass.walking;
      case 5:
      case 6:
      case 9:
      case 10:
        return TrainingClass.vehicle;
      default:
        return null;
    }
  }
}

enum RecordingMode {
  modeA('A', 'Continuous Single Activity'),
  modeB('B', 'Guided Circuit (Voice)'),
  modeC('C', 'Manual Labelling');

  final String code;
  final String label;
  const RecordingMode(this.code, this.label);

  static RecordingMode fromCode(String code) {
    return RecordingMode.values.firstWhere(
      (e) => e.code == code,
      orElse: () => RecordingMode.modeA,
    );
  }
}

class RoadType {
  static const int unknown = 0;
  static const int city = 1;
  static const int motorway = 2;
  static const int countryside = 3;
  static const int dirtRoad = 4;

  static const Map<int, String> labels = {
    city: 'City',
    motorway: 'Motorway',
    countryside: 'Countryside',
    dirtRoad: 'Dirt Road',
    unknown: 'Unknown',
  };
}

class ActivityLabel {
  final int coarse;
  final int fine;
  final String shortName;
  final String fullName;

  const ActivityLabel({
    required this.coarse,
    required this.fine,
    required this.shortName,
    required this.fullName,
  });

  static const ActivityLabel nullLabel = ActivityLabel(
    coarse: 0,
    fine: 0,
    shortName: 'Transition / Null',
    fullName: 'Null (0)',
  );

  static const List<ActivityLabel> allActivities = [
    ActivityLabel(coarse: 1, fine: 1, shortName: 'Stand Outside', fullName: 'Still;Stand;Outside'),
    ActivityLabel(coarse: 1, fine: 2, shortName: 'Stand Inside', fullName: 'Still;Stand;Inside'),
    ActivityLabel(coarse: 1, fine: 3, shortName: 'Sit Outside', fullName: 'Still;Sit;Outside'),
    ActivityLabel(coarse: 1, fine: 4, shortName: 'Sit Inside', fullName: 'Still;Sit;Inside'),
    ActivityLabel(coarse: 2, fine: 5, shortName: 'Walk Outside', fullName: 'Walking;Outside'),
    ActivityLabel(coarse: 2, fine: 6, shortName: 'Walk Inside', fullName: 'Walking;Inside'),
    ActivityLabel(coarse: 5, fine: 9, shortName: 'Car Driver', fullName: 'Car;Driver'),
    ActivityLabel(coarse: 5, fine: 10, shortName: 'Car Passenger', fullName: 'Car;Passenger'),
    ActivityLabel(coarse: 6, fine: 11, shortName: 'Bus Stand', fullName: 'Bus;Stand'),
    ActivityLabel(coarse: 6, fine: 12, shortName: 'Bus Sit', fullName: 'Bus;Sit'),
    ActivityLabel(coarse: 9, fine: 20, shortName: '2W Rider', fullName: 'Two-wheeler;Rider'),
    ActivityLabel(coarse: 9, fine: 21, shortName: '2W Pillion', fullName: 'Two-wheeler;Pillion'),
    ActivityLabel(coarse: 10, fine: 22, shortName: 'Auto Sit', fullName: 'Auto-rickshaw;Sit'),
  ];

  static const Set<int> validCoarseCodes = {0, 1, 2, 5, 6, 9, 10};
  static const Set<int> validFineCodes = {0, 1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 20, 21, 22};

  static const String stillExplanation =
      'Still means the body is not moving, even if the phone shakes or turns.';
  static const String walkingExplanation =
      'Walking means the person is taking steps.';

  static String? explanationForCoarse(int coarse) {
    if (coarse == 1) return stillExplanation;
    if (coarse == 2) return walkingExplanation;
    return null;
  }

  static ActivityLabel findByFine(int fine) {
    if (fine == 0) return nullLabel;
    return allActivities.firstWhere(
      (a) => a.fine == fine,
      orElse: () => nullLabel,
    );
  }
}
