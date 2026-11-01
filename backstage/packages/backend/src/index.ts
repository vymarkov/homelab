// Backstage backend for k8s-homelab (ADR-018): catalog + Pocket ID OIDC sign-in.
// Plugins are compiled in; adding one means a new image (ADR-018 Decision 2).
import { createBackend } from '@backstage/backend-defaults';

const backend = createBackend();
backend.add(import('@backstage/plugin-app-backend'));
backend.add(import('@backstage/plugin-auth-backend'));
backend.add(import('@backstage/plugin-auth-backend-module-oidc-provider'));
backend.add(import('@backstage/plugin-catalog-backend'));
backend.add(import('@backstage/plugin-catalog-backend-module-logs'));
backend.add(import('@backstage/plugin-kubernetes-backend'));
backend.add(import('@backstage-community/plugin-argocd-backend'));
backend.add(import('@internal/plugin-coder-workspaces-backend'));
backend.start();
