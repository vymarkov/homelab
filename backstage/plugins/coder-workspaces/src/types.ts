export type WorkspaceItem = {
  name: string;
  owner: string;
  templateDisplayName: string;
  outdated: boolean;
  lastUsedAt?: string;
  url: string;
};

export type WorkspacesResponse =
  | { state: 'disabled' }
  | { state: 'unavailable' }
  | { state: 'unauthorized' }
  | { state: 'forbidden' }
  | { state: 'no-coder-user'; email: string }
  | { state: 'no-email' }
  | { state: 'ok'; workspaces: WorkspaceItem[]; stoppedCount?: number };
