class AuthService {
  AuthService._();

  static const _users = <String, String>{
    'zaid': 'user123',
    'asem': 'user123',
  };

  static String? validate(String username, String password) {
    final normalized = username.trim().toLowerCase();
    final expected = _users[normalized];
    if (expected == null || expected != password) {
      return null;
    }
    return normalized;
  }

  static List<String> get testUsernames => _users.keys.toList();
}
