# ADR-037: OIDC clients and groups moved to pocket-id-operator (Argo rows
# platform-pocket-id-operator and platform-pocket-id-clients,
# helm/charts/pocket-id-clients). Terraform no longer talks to Pocket ID.
#
# These removed blocks make an existing deployment forget the Layer 3 objects
# without destroying them: the live clients, groups and Secrets stay, and the
# operator adopts them with the same client ids (docs/rollouts/ADR-037-pocket-id-operator.md).
# Run the rollout steps in order before the first apply of this version: the
# Secrets must carry the label managed-by=pocket-id-operator and argocd-oidc must
# exist first. On a cluster from zero the blocks are no-ops. Keep them for at
# least one release after every consumer has applied this version.
#
# Immich is not part of this module any more (ADR-034, #123): its client and the
# immich-users group stay in Pocket ID, managed by the consumer.

removed {
  from = pocketid_group.immich_users

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_group.coder_users

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_group.argocd_admins

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_group.homepage_users

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_group.backstage_users

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_group.onetimesecret_users

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_group.vaultwarden_users

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_group.forgejo_users

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_group.litellm_admins

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_group.hermes_users

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_group.t3_relay_users

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_client.immich

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_client.coder

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_client.argocd

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_client.homepage

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_client.backstage

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_client.onetimesecret

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_client.vaultwarden

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_client.forgejo

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_client.litellm

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_client.hermes

  lifecycle {
    destroy = false
  }
}

removed {
  from = pocketid_client.t3_relay

  lifecycle {
    destroy = false
  }
}

removed {
  from = kubernetes_secret_v1.coder_oidc

  lifecycle {
    destroy = false
  }
}

removed {
  from = kubernetes_secret_v1.homepage_oidc

  lifecycle {
    destroy = false
  }
}

removed {
  from = kubernetes_secret_v1.backstage_oidc

  lifecycle {
    destroy = false
  }
}

removed {
  from = kubernetes_secret_v1.onetimesecret_oidc

  lifecycle {
    destroy = false
  }
}

removed {
  from = kubernetes_secret_v1.vaultwarden_oidc

  lifecycle {
    destroy = false
  }
}

removed {
  from = kubernetes_secret_v1.forgejo_oidc

  lifecycle {
    destroy = false
  }
}

removed {
  from = kubernetes_secret_v1.litellm_oidc

  lifecycle {
    destroy = false
  }
}

removed {
  from = random_password.onetimesecret_oauth2_proxy_cookie

  lifecycle {
    destroy = false
  }
}
