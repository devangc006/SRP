class AppStrings {
  static const appTitle = 'BeatRecorder';
  static const privacyTitle = 'Privacy & Offline Recording';
  static const privacyBody =
      'BeatRecorder works 100% offline. It records motion sensors, GPS location, '
      'battery level, and activity labels using only a numeric participant ID. '
      'No names, phone numbers, accounts, or analytics are collected. '
      'Data stays on this device until you choose to export or share it.';
  static const iUnderstand = 'I Understand';

  static const setupTitle = 'New Recording Setup';
  static const participantIdLabel = 'Participant ID (number)';
  static const participantIdHint = 'e.g. 10 -> User10';
  static const phonePositionLabel = 'Phone Position';
  static const recordingModeLabel = 'Recording Mode';
  static const modeADesc = 'Mode A: Continuous single activity (countdown + tail trim)';
  static const modeBDesc = 'Mode B: Guided circuit (TTS voice cues + vibration)';
  static const modeCDesc = 'Mode C: Manual labelling (live buttons + undo)';

  static const handlingConditionLabel = 'How is the phone being handled?';
  static const environmentLabel = 'Environment';
  static const postureLabel = 'Posture';
  static const whichHandLabel = 'Which Hand';
  static const purposeLabel = 'Use this recording for';
  static const autoStopLabel = 'Auto-stop after N usable seconds';

  static const stillMeaning =
      'Still means the body is not moving, even if the phone shakes or turns.';
  static const walkingMeaning =
      'Walking means the person is taking steps.';

  static const protocolTitle = 'Recording Protocol';
  static const protocolTeamReminder =
      'Final test recordings must come from people who are not used for training.';
  static const recordNextCondition = 'Record Next Condition';

  static const gpsExplanation =
      'GPS helps only outdoors; indoors the model must rely on motion.';

  static const consentText =
      'The participant knows this phone records motion and location and agreed to take part.';

  static const optionalDetails = 'Optional Session Details';
  static const notesLabel = 'Notes (e.g. vehicle, route, weather)';
  static const roadTypeLabel = 'Road Type';
  static const ageGroupLabel = 'Age Group';
  static const heightRangeLabel = 'Height Range';
  static const shoeTypeLabel = 'Shoe Type';

  static const readinessChecklist = 'Device Readiness';
  static const restCalibration = '20 s Rest Calibration';
  static const restCalibrationHint =
      'Lay the phone still on a flat table for 20 seconds to measure noise floor and gyro bias.';
  static const startRecording = 'Start Recording';

  static const sessionsListTitle = 'Recorded Sessions';
  static const settingsTitle = 'Settings';
  static const apiModuleTitle = 'Activity Recognition Module (API.txt)';
  static const apiModuleSubtitle =
      'Uses Google Play Services ActivityRecognitionClient every 5 s (off by default for protocol recordings).';

  static const recoveryTitle = 'Unfinished Session Found';
  static const recoveryBody =
      'A previous recording did not finish cleanly. Would you like to recover and export it, or discard it?';
  static const recoverAndExport = 'Recover & Export';
  static const discard = 'Discard';

  static const stopRecordingPrompt = 'Hold Stop or confirm to end recording';
  static const confirmStopTitle = 'Stop Recording?';
  static const confirmStopBody = 'This will flush all sensor data and start SHL export.';
  static const cancel = 'Cancel';
  static const stop = 'Stop';

  static const exportingTitle = 'Exporting SHL Session...';
  static const qualityReportTitle = 'Session Quality Report';
  static const editorTitle = 'Trim & Relabel Editor';
  static const shareZip = 'Share ZIP';
  static const openFolderPath = 'Folder Path';
  static const deleteSession = 'Delete Session';
  static const recordAnother = 'Record Another';
}
