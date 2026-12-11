# Connect GitHub CLI

GADHD uses the active GitHub CLI account.
It does not use a custom OAuth app.

1. Run `gh auth login`.
2. Select GitHub.com.
3. Select the account that can read the target organizations.
4. Complete the GitHub CLI sign-in.
5. Run `./scripts/run-unsigned.sh --connect-github-cli`.
6. Open the GADHD menu-bar panel.
7. Confirm the connected login in Settings.

To change the connection, run `gh auth switch`.
Then select **Refresh account from GitHub CLI** in GADHD Settings.

GADHD rejects a reconnect if the login changes from the connected account.
This prevents a silent account switch.

The token stays in macOS Keychain.
GADHD does not copy the token into app preferences, queue files, or logs.

For an organization with SAML or restricted policy, authorize the GitHub CLI token through GitHub.
The app shows an explicit authorization error when GitHub blocks access.

