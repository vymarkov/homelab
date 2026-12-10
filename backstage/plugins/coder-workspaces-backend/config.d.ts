export interface Config {
  coder?: {
    /**
     * In-cluster Coder API base (no trailing slash).
     * @visibility backend
     */
    baseUrl?: string;
    /**
     * Coder session token. Set from env CODER_SESSION_TOKEN.
     * @visibility secret
     */
    token?: string;
    /**
     * Browser links to Coder (Tailscale URL).
     * @visibility frontend
     */
    externalUrl?: string;
    workspaces?: {
      /**
       * Latest-build statuses to include. Default [running].
       * Include stopped to show a "+N stopped" count.
       * @visibility backend
       */
      statuses?: string[];
      /**
       * Workspace-list cache TTL in seconds. Default 30.
       * @visibility backend
       */
      cacheTtlSeconds?: number;
      /**
       * Use backstage.io/source-location when no repo annotation is set.
       * Default false (ADR-024 F10).
       * @visibility backend
       */
      sourceLocationFallback?: boolean;
    };
  };
}
