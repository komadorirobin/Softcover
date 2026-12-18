# Privacy Policy for Softcover

**Last Updated: December 12, 2026**

## Overview

Softcover ("the App") is a native iOS client for Hardcover.app that helps you track your reading progress. This Privacy Policy explains how the App handles your information.

## Information We Collect

### Hardcover Sign-In Credentials
- The App uses Hardcover OAuth to connect your account
- OAuth access and refresh tokens are stored **locally on your device only** using iOS Keychain
- Existing users may continue to use a personal Hardcover API key; it is also stored in Keychain
- Credentials are transmitted only to Hardcover's official authorization and API services

### No Personal Data Collection
We do not collect, store, or transmit any of the following:
- Personal identification information
- Usage analytics or tracking data
- Crash reports or diagnostics
- Device information
- Location data
- Cookies or similar tracking technologies

## How We Use Information

### API Communication
- The App uses your OAuth access token or legacy API key to communicate directly with Hardcover's API (api.hardcover.app)
- Books, lists, progress and saved quotes are synced with Hardcover. The app sends ISBNs to Hardcover to find matching editions. Scanning alone does not add a book to your account.

### Local Storage
- Book cover images are temporarily cached on your device for performance
- User preferences (sort orders, settings) are stored locally using iOS UserDefaults
- Widget data is stored in a shared App Group for widget functionality
- Reading sessions and activity history used for pace estimates and reading insights are stored on your device
- Text recognition runs on your device. Softcover does not upload page images for quote recognition. Saving a quote sends the text, book information and any page number to Hardcover under your account settings
- Softcover Wrapped uses your reading history and local activity. Sharing a card sends the displayed information, including a quote if you chose one, to the destination you select

## Third-Party Services

### Hardcover.app
The App connects to Hardcover for book and account information. Please review Hardcover's privacy policy at [hardcover.app](https://hardcover.app) for information about how they handle your data.

### SharePlay
Starting a book club shares the book title and identifier with participants through Apple SharePlay. Messages you send include a spoiler threshold. Each participant’s device decides which messages to display. Spoiler hiding does not restrict access to the underlying message. Softcover keeps up to 200 posts in memory during the session and clears them locally when you leave. Other participants may retain copies.

## Data Retention

- Shared exports and copies kept by other participants follow the retention practices of the people and services you share them with
- Disconnecting Hardcover revokes the OAuth refresh token when possible and removes local credentials
- Disconnecting before deletion removes Keychain credentials; iOS may otherwise retain Keychain items for a later reinstall
- Deleting the App removes its caches and ordinary local app data
- To delete your reading data, you must do so through your Hardcover account

## Children's Privacy

The App does not knowingly collect information from children under 13. If you are under 13, please do not use this App without parental consent.

## Your Rights

You have the right to:
- Delete all local data by uninstalling the App
- Disconnect the Hardcover session in Softcover or revoke access through your Hardcover account
- Request information about data stored by Hardcover through their service

## Changes to This Policy

We may update this Privacy Policy from time to time. Changes will be posted on this page with an updated "Last Updated" date.

## Data Security

- OAuth tokens and legacy API keys are stored using iOS Keychain
- All communication with Hardcover uses HTTPS encryption
- Sharing exports and participating in a SharePlay discussion are optional

## International Users

The App can be used worldwide. Data is processed by Hardcover according to their privacy policy and terms of service.

## Contact

For questions about this Privacy Policy or the App:
- GitHub: [github.com/komadorirobin/Softcover](https://github.com/komadorirobin/Softcover)
- Open an issue on the GitHub repository

For questions about your reading data and account:
- Contact Hardcover directly through their website

## Consent

By using Softcover, you consent to this Privacy Policy and agree to its terms.

---

**Note:** This app is an independent client for Hardcover.app and is not officially affiliated with or endorsed by Hardcover.
