# Code signing policy

Rclone Mission Control is preparing to use SignPath for release signing. Until a release is explicitly identified as signed and its signature has been verified, users should treat its executable assets as unsigned.

Planned service attribution: **Free code signing provided by [SignPath.io](https://signpath.io/), certificate by [SignPath Foundation](https://signpath.org/).** This statement describes the intended signing service and does not claim that current or historical binaries are already signed.

## Project roles

- Author, committer and reviewer: [User-4945](https://github.com/User-4945)
- Release and signing approver: [User-4945](https://github.com/User-4945)

If additional maintainers join the project, this policy must be updated before they receive a signing role. Everyone with repository or signing access must use multi-factor authentication.

## Release signing rules

1. Signed artifacts must be produced from the public Rclone Mission Control repository and its committed build scripts.
2. Only Mission Control code and explicitly documented redistributable dependencies may be signed. Rclone binaries, Rclone configuration, credentials, runtime logs and user data are never signing inputs.
3. A release must pass its documented disposable regression tests and package-content audit before a signing request is approved.
4. Product name and version metadata must match the Git tag and GitHub release.
5. The desktop executable is signed before it is placed in the release package. The final Windows setup executable is signed after packaging.
6. Every signature must use SHA-256 and an RFC 3161 timestamp, and must pass Authenticode verification before publication.
7. Release checksums are calculated only after signing. Published checksums must match independently downloaded GitHub assets.
8. Every signing request requires manual approval by a listed signing approver.
9. Signing credentials and private keys must remain in the signing provider's protected service. They must never be committed to the repository, placed in a release asset or shared in an issue or chat.
10. Existing Git tags are not rewritten. A corrective build receives a new version and tag.

## Dependency and provenance policy

Mission Control's own code is licensed under MIT. Third-party components and their licences are documented in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md). Microsoft runtime/framework components used to run the Windows application are treated as redistributable System Libraries and are disclosed to the signing provider for eligibility review.

The release package must contain the project licence, third-party notices, privacy policy and this signing policy. The build fails when an installer-required file is omitted from the release allowlist.

## Incident response

If a signing credential, build runner or published artifact might be compromised, maintainers will pause signing and publication, investigate the affected commits and artifacts, notify the signing provider, request revocation when appropriate, and publish corrected assets under a new version. Suspect assets will not be silently replaced under an existing tag.
