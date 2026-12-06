import Testing
@testable import PRime

struct DispatchSpecTests {
    @Test func readsInputsOfAManualWorkflow() {
        let yaml = """
        name: Deploy
        on:
          push:
            branches: [main]
          workflow_dispatch:
            inputs:
              environment:
                description: 'Where to deploy'   # shown in the form
                required: true
                type: choice
                options:
                  - staging
                  - production
              dry_run:
                type: boolean
                default: true
        jobs:
          build:
            runs-on: macos-latest
        """
        let inputs = DispatchSpec.inputs(in: yaml)
        #expect(inputs?.map(\.name) == ["environment", "dry_run"])
        #expect(inputs?[0].options == ["staging", "production"])
        #expect(inputs?[0].isRequired == true)
        #expect(inputs?[0].defaultValue == "staging")
        #expect(inputs?[0].description == "Where to deploy")
        #expect(inputs?[1].type == "boolean")
        #expect(inputs?[1].defaultValue == "true")
    }

    @Test func aWorkflowWithoutTheTriggerCannotBeStarted() {
        #expect(DispatchSpec.inputs(in: "on:\n  push:\n  pull_request:\n") == nil)
    }

    @Test func aBareTriggerTakesNoInputs() {
        #expect(DispatchSpec.inputs(in: "on: workflow_dispatch\njobs: {}\n") == [])
        #expect(DispatchSpec.inputs(in: "on: [push, workflow_dispatch]\n") == [])
        #expect(DispatchSpec.inputs(in: "on:\n  workflow_dispatch:\n  push:\n") == [])
    }
}
