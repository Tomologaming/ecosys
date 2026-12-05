# To create a new release, follow the instructions below:

## Test the changes
To create a new release, make sure to test your changes via the normal Workflow run:

- [Create IPA Workflow out of main](https://github.com/Tomologaming/ecosys/actions/workflows/build-ios.yml)
- [Create Windows Workflow out of main](https://github.com/Tomologaming/ecosys/actions/workflows/build-windows.yml)
- [Create Android Workflow out of main](https://github.com/Tomologaming/ecosys/actions/workflows/build-android.yml)
## Push changes from main to Safe
After you tested all versions, make sure to run the Workflow [Promote Main to Safe](https://github.com/Tomologaming/ecosys/actions/workflows/promote-main-to-safe.yml), to push the changes made to main, to the Safe branch.

**Otherwise it won't work!**
## Run release workflow
The last step is to run the [Safe Release Workflow](https://github.com/Tomologaming/ecosys/actions/workflows/release-safe.yml)

It will look kind of like this:

![Example picture of starting the Safe Release workflow](./assets/SafeReleaseWorkflow.png "Safe Release Workflow")

You just 
- [ ] edit the version number (Release version...) and the
- [ ] description which is the changelog of what this update includes. Details are not required but you can add them. 

and then the Release is to find [**HERE**](github.com/tomologaming/ecosys/releases). 
You did it 🥳!

I would recommend to let some more people look over the app, as four (or more) eyes see more than two.

