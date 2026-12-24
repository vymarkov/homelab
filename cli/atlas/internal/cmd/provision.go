package cmd

import (
	"github.com/spf13/cobra"
)

// newProvisionCmd creates the "atlas provision" command.
func newProvisionCmd() *cobra.Command {
	return &cobra.Command{
		Use:   "provision",
		Short: "Provision an existing cluster target",
		Long: `Provision an existing cluster target with the Terraform module.

This command is accepted but not yet implemented. Use "atlas up --local" for
local k3d clusters.`,
		RunE: func(cmd *cobra.Command, args []string) error {
			return Usage("atlas provision (existing-cluster targets) is not in this build; use `atlas up --local`")
		},
	}
}
