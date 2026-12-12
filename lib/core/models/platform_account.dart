class PlatformAccount {
  const PlatformAccount({
    required this.platformId,
    required this.userId,
    required this.nickname,
    this.avatarUrl,
    this.isVip = false,
    this.vipLabel,
    this.loggedInAt,
  });

  final String platformId;
  final String userId;
  final String nickname;
  final String? avatarUrl;
  final bool isVip;
  final String? vipLabel;
  final DateTime? loggedInAt;

  Map<String, dynamic> toJson() => {
        'platformId': platformId,
        'userId': userId,
        'nickname': nickname,
        'avatarUrl': avatarUrl,
        'isVip': isVip,
        'vipLabel': vipLabel,
        'loggedInAt': loggedInAt?.toIso8601String(),
      };

  factory PlatformAccount.fromJson(Map<String, dynamic> json) {
    return PlatformAccount(
      platformId: json['platformId'] as String? ?? '',
      userId: json['userId']?.toString() ?? '',
      nickname: json['nickname'] as String? ?? '已登录用户',
      avatarUrl: json['avatarUrl'] as String?,
      isVip: json['isVip'] as bool? ?? false,
      vipLabel: json['vipLabel'] as String?,
      loggedInAt: json['loggedInAt'] != null
          ? DateTime.tryParse(json['loggedInAt'].toString())
          : null,
    );
  }
}
