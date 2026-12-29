# Contributing

Bug reports, translations and fixes are welcome. New here? Look for issues labeled [good first issue](https://github.com/Glimmothy/sunset-vault/labels/good%20first%20issue).

## Before you start

- **Use made-up data only.** Never put real passwords, email addresses, backups or CSV files in an issue, a test or a screenshot. Addresses in code and tests end in `example.com`.
- **Found a security problem?** Don't open a public issue. See [the security review](docs/SECURITY.md#found-something).
- For anything bigger than a small fix, open an issue first, so nobody does work in vain.

## The rules of the app

These are what make it safe to use, so changes that break them can't go in:

1. No internet access, no tracking and no third-party code.
2. Passwords live only in the Keychain. Never in the data file, settings, logs, notifications or error messages.
3. Showing, copying or exporting a password always asks for Touch ID or the Mac password.
4. Encryption comes only from Apple's own frameworks.
5. Data saved by an older version must still open. Add a test when you change what is stored.
6. Nothing that fails halfway may lose data. Add a test that makes it fail.
7. Artwork is original.

## Set up

You need a Mac with Apple silicon and Xcode 27. The app must also work on macOS 15 and 26, so don't use anything newer without a fallback. No Apple developer account is needed.

1. Fork the repository on GitHub, then clone your fork and open the folder in Terminal.
2. Turn on the check that stops a commit or push with private data in it:

   ```bash
   git config core.hooksPath scripts/hooks
   ```

   It also warns when your commits would show your email address to everyone.
3. Open `SunsetVault.xcodeproj` in Xcode.

**Try the app without touching your own data.** In Xcode, choose **Product > Scheme > Edit Scheme > Run > Arguments** and add `-demo`. The app then starts with made-up accounts, skips Touch ID and forgets everything when you quit. Without it, a build from Xcode uses the same data as an installed Sunset Vault.

## Run the tests

Press **Cmd+U** in Xcode, or run this in Terminal:

```bash
xcodebuild test -quiet -project SunsetVault.xcodeproj -scheme SunsetVault -destination 'platform=macOS'
```

If Terminal says that `xcodebuild` requires Xcode, run `sudo xcode-select -s /Applications/Xcode.app` once.

Tests never read your own passwords. They keep their data in memory and temporary folders, apart from one made-up Keychain item that is deleted again.

## Make a change

1. Make a branch and keep each commit small.
2. For a bug, first add a test that fails because of it.
3. If you changed texts in the app, build once in Xcode, then collect them for translation. Give the script the folder Xcode builds in:

   ```bash
   scripts/update-strings.sh ~/Library/Developer/Xcode/DerivedData/SunsetVault-*
   ```
4. Run the tests, open a pull request and say in plain words what changed. Add a screenshot with demo data if it can be seen.

GitHub then runs the private data check, all tests on macOS 15, 26 and 27, and a release build on your pull request. Fix anything that fails before asking for a review.
