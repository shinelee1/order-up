# Publish on GitHub

1. Make a GitHub account if needed.
2. Install GitHub CLI using `brew install gh` if Homebrew is installed, or from https://cli.github.com/.
3. Quit any running copy of Order Up. Extract the repository-ready ZIP, then open Terminal in the OrderUp-GitHub folder.
4. Run:

   ```sh
   bash publish.command
   ```

5. Follow the GitHub sign-in prompt and select a licensing option. The script asks for explicit confirmation before uploading. It compiles and verifies the universal app, creates a DMG, pushes a new public repository named `order-up` to your authenticated account, and uploads the DMG as a preview release. It stops if the repository already exists or if compilation fails.
6. Share the release page printed by Terminal. Source ZIPs are also available from GitHub's release page.

The disk image is signed ad hoc, not Developer ID-signed or notarized. For general distribution, obtain a Developer ID certificate through Apple and follow Apple's notarization requirements. You may choose to publish source first and only attach a tested, notarized binary later.

If a repository was created and only the release upload failed, do not rerun the entire script. After checking that the correct public repository and build are present, use `gh release create` with the version tag and the two files in dist/; see https://cli.github.com/manual/gh_release_create.

## Later updates

Make changes in this repository, test them on a Mac, update the version in Info.plist and release notes, commit, and push. The macOS CI workflow will check compilation and packaging. A new release is a separate explicit step; publishing a commit doesn't automatically publish a binary.
