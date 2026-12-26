/// 模型座標，單位約等於公尺。x 往被畫的人的左手邊，y 往上，z 往正面。
typedef Vec3 = ({double x, double y, double z});

/// 可以選擇的身體部位。名稱都以受傷的人自己的左右為準。
enum BodyPart {
  head('頭部', front: '臉部', back: '後腦'),
  neck('頸部', front: '頸部前側', back: '後頸'),
  chest('胸側', front: '胸部', back: '上背部'),
  abdomen('腰側', front: '腹部', back: '下背部'),
  hip('髖部', front: '下腹部', back: '臀部'),
  leftShoulder('左肩'),
  rightShoulder('右肩'),
  leftUpperArm('左上臂'),
  rightUpperArm('右上臂'),
  leftElbow('左手肘'),
  rightElbow('右手肘'),
  leftForearm('左前臂'),
  rightForearm('右前臂'),
  leftHand('左手'),
  rightHand('右手'),
  leftThigh('左大腿', front: '左大腿前側', back: '左大腿後側'),
  rightThigh('右大腿', front: '右大腿前側', back: '右大腿後側'),
  leftKnee('左膝', back: '左膝後側'),
  rightKnee('右膝', back: '右膝後側'),
  leftShin('左小腿', front: '左小腿前側', back: '左小腿後側'),
  rightShin('右小腿', front: '右小腿前側', back: '右小腿後側'),
  leftFoot('左腳'),
  rightFoot('右腳');

  final String label;
  final String? front, back;
  const BodyPart(this.label, {this.front, this.back});
}

/// 傷口在人體模型上的位置。
class BodyLocation {
  final BodyPart part;
  final Vec3 point;

  /// 表面朝向，正值是身體正面，負值是背面。
  final double facing;

  const BodyLocation(this.part, this.point, this.facing);

  String get label {
    if (facing > 0.35) return part.front ?? part.label;
    if (facing < -0.35) return part.back ?? part.label;
    return part.label;
  }

  Map<String, Object> toJson() => {
        'part': part.name,
        'x': point.x, 'y': point.y, 'z': point.z,
        'facing': facing,
      };

  static BodyLocation fromJson(Map<String, dynamic> r) {
    double number(String key) => (r[key] as num).toDouble();
    return BodyLocation(
      BodyPart.values.byName(r['part'] as String),
      (x: number('x'), y: number('y'), z: number('z')),
      number('facing'),
    );
  }
}
