terraform {
  required_version = ">= 1.11.0, < 2.0.0"

  required_providers {
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }

  # Every step shares ONE state file, so each step continues where the
  # previous one stopped. Never share a local state file like this in a team.
  backend "local" {
    path = "../refactor-lab.tfstate"
  }
}
