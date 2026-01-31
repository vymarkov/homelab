# Generate a random secret for the tunnel (only used for initial creation)
resource "random_id" "tunnel_secret" {
  count = var.linkding_enabled ? 1 : 0

  byte_length = 32
}

# Create the Cloudflare Tunnel
resource "cloudflare_zero_trust_tunnel_cloudflared" "linkding" {
  count = var.linkding_enabled ? 1 : 0

  account_id = var.cloudflare_account_id
  name       = "linkding-tunnel"
  secret     = random_id.tunnel_secret[0].b64_std

  lifecycle {
    ignore_changes = [secret]
  }
}

# Configure the tunnel ingress rules
resource "cloudflare_zero_trust_tunnel_cloudflared_config" "linkding" {
  count = var.linkding_enabled ? 1 : 0

  account_id = var.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.linkding[0].id

  config {
    ingress_rule {
      hostname = var.linkding_hostname
      service  = "http://linkding.linkding.svc.cluster.local:9090"
    }
    # Catch-all rule (required)
    ingress_rule {
      service = "http_status:404"
    }
  }
}

# Create DNS CNAME record pointing to the tunnel
resource "cloudflare_record" "linkding" {
  count = var.linkding_enabled ? 1 : 0

  zone_id = var.cloudflare_zone_id
  name    = "linkding"  # Subdomain only, Cloudflare adds the zone
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.linkding[0].id}.cfargotunnel.com"
  proxied = true
  ttl     = 1 # Auto TTL when proxied
}

# Output the tunnel token for the cloudflared deployment
output "tunnel_token" {
  description = "Tunnel token for cloudflared (sensitive)"
  value       = var.linkding_enabled ? cloudflare_zero_trust_tunnel_cloudflared.linkding[0].tunnel_token : null
  sensitive   = true
}
