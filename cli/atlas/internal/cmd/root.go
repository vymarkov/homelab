package cmd

import (
	"time"

	"github.com/spf13/cobra"
)

// NewRoot creates the root command for the atlas CLI.
func NewRoot(version string) *cobra.Command {
	rootCmd := &cobra.Command{
		Use:           "atlas",
		Short:         "Homelab management CLI",
		Long:          "Atlas manages k3d clusters, Kubernetes resources, and infrastructure.",
		Version:       version,
		SilenceUsage:  true,
		SilenceErrors: true,
		PersistentPreRunE: func(cmd *cobra.Command, args []string) error {
			ConfigureLogging(logFormat, verbose, quiet, cmd.ErrOrStderr())
			return nil
		},
	}

	rootCmd.SetVersionTemplate("{{.Name}} version {{.Version}}\n")

	// Persistent flags available to all subcommands.
	rootCmd.PersistentFlags().StringVar(&configPath, "config", "atlas.yaml", "config file path")
	rootCmd.PersistentFlags().StringVar(&envName, "env", "", "environment name")
	rootCmd.PersistentFlags().StringVar(&logFormat, "log-format", "text", "log format: text, json")
	rootCmd.PersistentFlags().BoolVar(&verbose, "verbose", false, "enable verbose output")
	rootCmd.PersistentFlags().BoolVarP(&quiet, "quiet", "q", false, "suppress non-essential output")
	rootCmd.PersistentFlags().DurationVar(&waitTimeout, "timeout", 0, "total budget for each bootstrap wait (default: just parity budgets)")
	rootCmd.PersistentFlags().BoolVar(&dryRun, "dry-run", false, "print resolved actions without executing")

	// Register subcommands.
	rootCmd.AddCommand(newUpCmd())
	rootCmd.AddCommand(newProvisionCmd())

	return rootCmd
}

var (
	configPath  string
	envName     string
	logFormat   string
	verbose     bool
	quiet       bool
	waitTimeout time.Duration
	dryRun      bool
	inToolsDir  string
)
