# To create a new release, follow the instructions below:

## Test the changes
To create a new release, make sure to test your changes via the normal Workflow run:

- [Create IPA Workflow out of main](https://github.com/Tomologaming/ecosys/actions/workflows/build-ios.yml)
- [Create Windows Workflow out of main](https://github.com/Tomologaming/ecosys/actions/workflows/build-windows.yml)
- [Create Android Workflow out of main](https://github.com/Tomologaming/ecosys/actions/workflows/build-android.yml)
## Push changes from main to Safe
After you tested all versions, make sure to run the Workflow [Promote Main to Safe](https://github.com/Tomologaming/ecosys/actions/workflows/promote-main-to-safe.yml), to push the changes made to main, to the Safe branch.

**Otherwise it won't work!**
## Release signing key
Releases and official build attestations are signed with the Ed25519 project key (see `docs/update-signing.md`).

- The **public** key is committed in `security/ecosys-release-public-key.txt` and embedded in the Rust core (`core/src/security.rs`).
- The **private** key (64 hex characters, 32-byte seed) must exist only as the repository secret `ECOSYS_RELEASE_SIGNING_KEY` (Settings → Secrets and variables → Actions). Never commit it, paste it into an issue or put it in a workflow file.
- Generate a new key pair only when rotating keys: `cargo run --manifest-path core/Cargo.toml --bin ecosys-release -- keygen --public-out security/ecosys-release-public-key.txt`. Store the private half in the secret and update `PROJECT_PUBLIC_KEY_HEX` in `core/src/security.rs`; ship a client release signed with the old key before switching the secret.
- Before a run, check that the secret exists. The release workflows fail clearly if `ECOSYS_RELEASE_SIGNING_KEY` is missing or does not match the committed public key.

## Run release workflow
The last step is to run the [Safe Release Workflow](https://github.com/Tomologaming/ecosys/actions/workflows/release-safe.yml)

It will look kind of like this:

![Example picture of starting the Safe Release workflow](./assets/SafeReleaseWorkflow.png "Safe Release Workflow")

You just 
- [ ] edit the version number (Release version...) and the
- [ ] description which is the changelog of what this update includes. Details are not required but you can add them. 

and then the Release is to find [**HERE**](github.com/tomologaming/ecosys/releases).

The [Sign Release Assets workflow](.github/workflows/sign-release.yml) runs automatically when a release is published (or can be started manually with the tag). It verifies the secret against the committed public key, uploads a detached `.sig` file for every release asset and creates the signed Windows update manifest `ecosys-update.json` plus `ecosys-update.json.sig`. Only after that does the Windows auto-update offer the new version. Offline updates use the same files from a USB drive or folder (see `docs/update-signing.md`).

You did it 🥳!

I would recommend to let some more people look over the app, as four (or more) eyes see more than two.

