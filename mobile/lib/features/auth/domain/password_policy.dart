/// Sign-up password policy (mirrored by the server): at least 8 characters with a letter and a digit.
const minPasswordLength = 8;

bool isStrongPassword(String password) =>
    password.length >= minPasswordLength &&
    password.length <= 128 &&
    password.contains(RegExp(r'[A-Za-z؀-ۿ]')) &&
    password.contains(RegExp(r'[0-9٠-٩]'));
