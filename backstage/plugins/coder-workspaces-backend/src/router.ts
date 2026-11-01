import type { HttpAuthService } from '@backstage/backend-plugin-api';
import express from 'express';
import Router from 'express-promise-router';
import type { CoderWorkspacesService } from './service';

export async function createRouter(options: {
  httpAuth: HttpAuthService;
  service: CoderWorkspacesService;
}): Promise<express.Router> {
  const { httpAuth, service } = options;
  const router = Router();
  router.use(express.json());

  router.get('/v1/workspaces', async (req, res) => {
    const credentials = await httpAuth.credentials(req, {
      allow: ['user'],
      allowLimitedAccess: true,
    });
    const userEntityRef = credentials.principal.userEntityRef;
    const entityRef = String(req.query.entityRef ?? '');
    const body = await service.listForRequest({
      entityRef,
      userEntityRef,
      credentials,
    });
    res.status(200).json(body);
  });

  return router;
}
