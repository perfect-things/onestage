import OneStageCore

// Entry point. Everything else lives in OneStageCore so it can be unit-tested.
// `onestage <command>` is the CLI: it talks to the running app and exits here.
OneStageCLI.runIfRequested()
OneStageApp.run()
