# Custom CoreDNS (Talos-owned via inlineManifests).
# Stock Talos CoreDNS is disabled — it overwrites ConfigMap edits
# (config.k8s.io/owning-inventory). Must match terraform/ DNSConfig pin:
# var.tailscale_nameserver_cluster_ip (default 10.96.0.20).

variable "tailscale_nameserver_cluster_ip" {
  description = "ClusterIP of Tailscale DNSConfig nameserver Service. CoreDNS forwards ts.net here. Must match terraform/ var.tailscale_nameserver_cluster_ip."
  type        = string
  default     = "10.96.0.20"
}

variable "coredns_image" {
  description = "CoreDNS container image (match running cluster unless upgrading)"
  type        = string
  default     = "registry.k8s.io/coredns/coredns:v1.14.7"
}

locals {
  coredns_corefile = chomp(<<-COREFILE
.:53 {
    errors
    health {
        lameduck 5s
    }
    ready
    log . {
        class error
    }
    prometheus :9153

    kubernetes cluster.local in-addr.arpa ip6.arpa {
        pods insecure
        fallthrough in-addr.arpa ip6.arpa
        ttl 30
    }
    forward . /etc/resolv.conf {
       max_concurrent 1000
    }
    cache 30 {
       disable success cluster.local
       disable denial cluster.local
    }
    loop
    reload
    loadbalance
}
ts.net:53 {
    errors
    cache 30
    forward . ${var.tailscale_nameserver_cluster_ip}
}
COREFILE
  )
  # Multi-doc YAML for cluster.inlineManifests (Talos applies as a unit).
  coredns_inline_manifest = join("\n---\n", [
    yamlencode({
      apiVersion = "v1"
      kind       = "ServiceAccount"
      metadata = {
        name      = "coredns"
        namespace = "kube-system"
      }
    }),
    yamlencode({
      apiVersion = "rbac.authorization.k8s.io/v1"
      kind       = "ClusterRole"
      metadata = {
        name = "system:coredns"
      }
      rules = [
        {
          apiGroups = [""]
          resources = ["endpoints", "services", "pods", "namespaces"]
          verbs     = ["list", "watch"]
        },
        {
          apiGroups = ["discovery.k8s.io"]
          resources = ["endpointslices"]
          verbs     = ["list", "watch"]
        },
      ]
    }),
    yamlencode({
      apiVersion = "rbac.authorization.k8s.io/v1"
      kind       = "ClusterRoleBinding"
      metadata = {
        name = "system:coredns"
      }
      roleRef = {
        apiGroup = "rbac.authorization.k8s.io"
        kind     = "ClusterRole"
        name     = "system:coredns"
      }
      subjects = [
        {
          kind      = "ServiceAccount"
          name      = "coredns"
          namespace = "kube-system"
        },
      ]
    }),
    yamlencode({
      apiVersion = "v1"
      kind       = "ConfigMap"
      metadata = {
        name      = "coredns"
        namespace = "kube-system"
      }
      data = {
        Corefile = local.coredns_corefile
      }
    }),
    yamlencode({
      apiVersion = "apps/v1"
      kind       = "Deployment"
      metadata = {
        name      = "coredns"
        namespace = "kube-system"
        labels = {
          "k8s-app"            = "kube-dns"
          "kubernetes.io/name" = "CoreDNS"
        }
      }
      spec = {
        replicas = 2
        strategy = {
          type = "RollingUpdate"
          rollingUpdate = {
            maxUnavailable = 1
          }
        }
        selector = {
          matchLabels = {
            "k8s-app" = "kube-dns"
          }
        }
        template = {
          metadata = {
            labels = {
              "k8s-app" = "kube-dns"
            }
          }
          spec = {
            priorityClassName  = "system-cluster-critical"
            serviceAccountName = "coredns"
            dnsPolicy          = "Default"
            tolerations = [
              {
                key      = "node-role.kubernetes.io/control-plane"
                operator = "Exists"
                effect   = "NoSchedule"
              },
            ]
            affinity = {
              podAntiAffinity = {
                preferredDuringSchedulingIgnoredDuringExecution = [
                  {
                    weight = 100
                    podAffinityTerm = {
                      labelSelector = {
                        matchExpressions = [
                          {
                            key      = "k8s-app"
                            operator = "In"
                            values   = ["kube-dns"]
                          },
                        ]
                      }
                      topologyKey = "kubernetes.io/hostname"
                    }
                  },
                ]
              }
            }
            containers = [
              {
                name            = "coredns"
                image           = var.coredns_image
                imagePullPolicy = "IfNotPresent"
                args            = ["-conf", "/etc/coredns/Corefile"]
                env = [
                  {
                    name  = "GOMEMLIMIT"
                    value = "161MiB"
                  },
                ]
                ports = [
                  { containerPort = 53, name = "dns", protocol = "UDP" },
                  { containerPort = 53, name = "dns-tcp", protocol = "TCP" },
                  { containerPort = 9153, name = "metrics", protocol = "TCP" },
                ]
                resources = {
                  limits = {
                    memory = "170Mi"
                  }
                  requests = {
                    cpu    = "100m"
                    memory = "70Mi"
                  }
                }
                livenessProbe = {
                  httpGet = {
                    path   = "/health"
                    port   = 8080
                    scheme = "HTTP"
                  }
                  initialDelaySeconds = 60
                  timeoutSeconds      = 5
                  periodSeconds       = 10
                  failureThreshold    = 5
                }
                readinessProbe = {
                  httpGet = {
                    path   = "/ready"
                    port   = 8181
                    scheme = "HTTP"
                  }
                  timeoutSeconds   = 1
                  periodSeconds    = 10
                  failureThreshold = 3
                }
                securityContext = {
                  allowPrivilegeEscalation = false
                  readOnlyRootFilesystem   = true
                  capabilities = {
                    add  = ["NET_BIND_SERVICE"]
                    drop = ["ALL"]
                  }
                }
                volumeMounts = [
                  {
                    name      = "config-volume"
                    mountPath = "/etc/coredns"
                    readOnly  = true
                  },
                ]
              },
            ]
            volumes = [
              {
                name = "config-volume"
                configMap = {
                  name = "coredns"
                  items = [
                    {
                      key  = "Corefile"
                      path = "Corefile"
                    },
                  ]
                }
              },
            ]
          }
        }
      }
    }),
    yamlencode({
      apiVersion = "v1"
      kind       = "Service"
      metadata = {
        name      = "kube-dns"
        namespace = "kube-system"
        annotations = {
          "prometheus.io/port"   = "9153"
          "prometheus.io/scrape" = "true"
        }
        labels = {
          "k8s-app"                       = "kube-dns"
          "kubernetes.io/cluster-service" = "true"
          "kubernetes.io/name"            = "CoreDNS"
        }
      }
      spec = {
        clusterIP = "10.96.0.10"
        selector = {
          "k8s-app" = "kube-dns"
        }
        ports = [
          { name = "dns", port = 53, protocol = "UDP", targetPort = 53 },
          { name = "dns-tcp", port = 53, protocol = "TCP", targetPort = 53 },
          { name = "metrics", port = 9153, protocol = "TCP", targetPort = 9153 },
        ]
      }
    }),
  ])

  # Control-plane cluster patch: disable stock CoreDNS, inject custom stack.
  coredns_cluster_patch = {
    cluster = {
      coreDNS = {
        disabled = true
      }
      inlineManifests = [
        {
          name     = "coredns-ts-net"
          contents = local.coredns_inline_manifest
        },
      ]
    }
  }
}
