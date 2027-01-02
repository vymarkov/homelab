# Plan-only checks with a mocked kubernetes provider (no cluster needed).
# Run from this module directory: terraform init -backend=false && terraform test

mock_provider "kubernetes" {}

variables {
  env             = "sandbox"
  cursor_api_key  = "test-cursor-key"
  github_pat      = "test-pat"
  github_username = "test-user"
  config = {
    enabled            = true
    mode               = "my_machines"
    replicas           = 2
    image              = "ghcr.io/example/devcontainer:test"
    workspace_repo_url = "https://github.com/example/homelab.git"
    dotfiles_repo_url  = "https://github.com/example/dotfiles.git"
  }
}

run "fixed_replicas_when_deployed" {
  command = plan

  module {
    source = "./tests/harness"
  }

  assert {
    condition     = output.deploy
    error_message = "Deploy gate should pass with all secrets set."
  }

  assert {
    condition     = jsonencode(output.machine_names) == jsonencode(["homelab-cursor-agent-sandbox-0", "homelab-cursor-agent-sandbox-1"])
    error_message = "machine_names must list one name per configured replica."
  }

  assert {
    condition     = output.replicas == 2
    error_message = "StatefulSet spec.replicas must equal config.replicas (no HPA-managed null)."
  }
}

run "disabled_creates_nothing" {
  command = plan

  module {
    source = "./tests/harness"
  }

  variables {
    config = {
      enabled            = false
      mode               = "my_machines"
      replicas           = 1
      image              = "ghcr.io/example/devcontainer:test"
      workspace_repo_url = "https://github.com/example/homelab.git"
      dotfiles_repo_url  = "https://github.com/example/dotfiles.git"
    }
  }

  assert {
    condition     = !output.deploy && length(output.machine_names) == 0 && output.replicas == 0
    error_message = "enabled = false must not deploy workers."
  }
}

run "zero_replicas_pauses_workers" {
  command = plan

  module {
    source = "./tests/harness"
  }

  variables {
    config = {
      enabled            = true
      mode               = "my_machines"
      replicas           = 0
      image              = "ghcr.io/example/devcontainer:test"
      workspace_repo_url = "https://github.com/example/homelab.git"
      dotfiles_repo_url  = "https://github.com/example/dotfiles.git"
    }
  }

  assert {
    condition     = output.deploy && output.replicas == 0 && length(output.machine_names) == 0
    error_message = "replicas = 0 must keep the namespace/StatefulSet (and PVCs) but run no pods."
  }
}

run "empty_dotfiles_repo_url_plans" {
  command = plan

  module {
    source = "./tests/harness"
  }

  variables {
    config = {
      enabled            = true
      mode               = "my_machines"
      replicas           = 1
      image              = "ghcr.io/example/devcontainer:test"
      workspace_repo_url = "https://github.com/example/homelab.git"
      dotfiles_repo_url  = ""
    }
  }

  assert {
    condition     = output.deploy && output.replicas == 1
    error_message = "An empty dotfiles_repo_url (skip dotfiles) must still deploy."
  }
}

run "dotfiles_url_reaches_the_worker" {
  command = plan

  module {
    source = "./tests/harness"
  }

  assert {
    condition     = contains(output.worker_env_names, "DOTFILES_URL")
    error_message = "config.dotfiles_repo_url must reach start.sh as DOTFILES_URL (it has no owner default any more)."
  }
}

run "workspace_repo_url_reaches_the_worker" {
  command = plan

  module {
    source = "./tests/harness"
  }

  assert {
    condition     = contains(output.worker_env_names, "WORKER_DIR_URL")
    error_message = "config.workspace_repo_url must reach start.sh as WORKER_DIR_URL (it has no owner default any more)."
  }
}

run "empty_workspace_repo_url_when_disabled" {
  command = plan

  module {
    source = "./tests/harness"
  }

  variables {
    config = {
      enabled            = false
      mode               = "my_machines"
      replicas           = 1
      image              = "ghcr.io/example/devcontainer:test"
      workspace_repo_url = ""
      dotfiles_repo_url  = ""
    }
  }

  assert {
    condition     = !output.deploy
    error_message = "enabled = false must plan with an empty workspace_repo_url."
  }
}

run "resource_policy_binding_off_by_default" {
  command = plan

  module {
    source = "./tests/harness"
  }

  assert {
    condition     = output.resource_policy_binding == null
    error_message = "The ADR-060 binding must stay off until resource_policy_binding is true."
  }
}

run "resource_policy_binding_selects_the_agent_pods" {
  command = plan

  module {
    source = "./tests/harness"
  }

  variables {
    resource_policy_binding = true
  }

  # kubernetes_manifest builds a REST client even under mock_provider.
  override_resource {
    target = module.agents.kubernetes_manifest.resource_policy_binding
  }

  assert {
    condition     = output.resource_policy_binding.namespaceSelector.matchLabels["kubernetes.io/metadata.name"] == "cursor-agents"
    error_message = "The binding must select the agents' namespace."
  }
  assert {
    condition     = output.resource_policy_binding.objectSelector.matchLabels == { app = "cursor-agent-sandbox" }
    error_message = "The binding must select the StatefulSet Pod label app=cursor-agent-<env>."
  }
}
