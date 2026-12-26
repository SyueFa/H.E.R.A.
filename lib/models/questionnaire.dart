/// 傷口類型。
enum WoundType {
  abrasion('擦傷'),
  cut('割傷'),
  laceration('撕裂傷'),
  other('其他');

  final String label;
  const WoundType(this.label);
}

/// 拍照前的急症檢查。任一項成立就建議先就醫，不進入拍照。
enum EmergencySign {
  bleeding('血止不住，或噴血、難以控制'),
  numbOrImmobile('傷口附近麻木，或難以活動'),
  largeOrDeep('傷口很大或很深'),
  embeddedObject('有東西插在傷口裡'),
  severeFaceOrPalmCut('臉部或手掌的嚴重割傷');

  final String label;
  const EmergencySign(this.label);
}

/// 每次追蹤的症狀問卷。照片看不出這些徵兆，任一項成立就建議就醫。
enum WarningSymptom {
  worseningPain('疼痛越來越嚴重'),
  worseningSwelling('腫脹越來越嚴重'),
  spreadingRedness('周圍發紅的範圍變大'),
  pus('有膿'),
  feverOrUnwell('發燒或全身不舒服'),
  dirty('傷口有泥土或洗不乾淨'),
  bite('被人或動物咬傷');

  final String label;
  const WarningSymptom(this.label);
}
