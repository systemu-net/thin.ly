# Access for thin.ly creator media

Use the deployment profile for the target AWS account. In the policy templates,
replace `ACCOUNT_ID` with its 12-digit ID, `MEDIA_BUCKET` with the creator bucket
name and `INSTANCE_PROFILE` with the EC2 instance profile name including its IAM path.
This setup targets a new standard distribution using its AWS hostname.
It leaves the main site, custom domains and DNS alone.

## Give the deployment user temporary access

1. Open [IAM Policies](https://console.aws.amazon.com/iam/home#/policies), choose **Create policy → JSON** and paste [cloudfront-setup.json](cloudfront-setup.json).
   Name the customer-managed policy `ThinlyMediaSetup`. It exceeds the [inline user policy limit](https://docs.aws.amazon.com/IAM/latest/UserGuide/reference_iam-quotas.html).
2. Open the deployment user in [IAM Users](https://console.aws.amazon.com/iam/home#/users), choose **Add permissions → Attach policies directly**, and select `ThinlyMediaSetup`.
   This supplements the existing Elastic Beanstalk deployment permissions.
   The user can change the creator bucket policy and environment configuration.
   Remove the setup policy after verifying the release.
3. The deployment user can read the EC2 instance profile with `iam:GetInstanceProfile`.
   Confirm the role inside that profile and check which instances use it.
   Attach [cloudfront-runtime.json](cloudfront-runtime.json) to that role as `ThinlyMediaRuntime`.
   It grants the instances access to the signing secret and invalidation of media in the tagged distribution.
   Keep it after setup. The secret uses the default Secrets Manager key.
   If the role is shared, other instances using it would also get access to the signing key.
   Use a dedicated role in that case.

## Activate the Pro plan

Create the public key, trusted key group, CORS response headers policy, origin access control
and the `thinly-creator-media` global WAF web ACL in US East (N. Virginia).
Use `CreateDistributionWithTags` with the single tag `Project=thinly-creator-media`.
Set the WAF ARN and complete cache behaviors on creation. The policy grants no
general update or delete access to existing distributions. Only `media/public/*`
is open. Require signed URLs for private content. Restrict origin reads to the
new distribution ARN and the intended media variants. Exclude raw uploads and
shop files. Preserve existing bucket restrictions and worker access.

Request [CloudFront Pro](https://docs.aws.amazon.com/PricingPlanManager/latest/UserGuide/plans.html)
with explicit `MANUAL` approval. Have the billing administrator verify the
distribution, WAF ACL and $15 monthly price, then approve the pending subscription
with [ApprovePaidSubscription](https://docs.aws.amazon.com/PricingPlanManager/latest/UserGuide/getting-started-pricingplanmanager-api.html).
The alternative [cloudfront-approve.json](cloudfront-approve.json) delegates paid
approval account-wide. AWS provides no Pro-only dollar restriction on this
permission. Only attach it temporarily if delegating approval, then remove it.
While pending, usage is billed at pay-as-you-go rates. Verify `ACTIVE` before
granting origin reads or directing users to CloudFront.

Set the four `MEDIA_CDN_*` settings in [C6](../../DEPLOY_CHECKLIST.md#optional-cloudfront-deployment),
using the distribution hostname without a scheme. Use a Secrets Manager reference
for the private key. Verify public reads, private signatures, rejection of unsigned
private reads, direct upload, privacy changes and invalidation before restricting
direct signed S3 downloads. A later switch to `media.thin.ly` needs a matching
ACM certificate in us-east-1, DNS validation and a DNS-only CNAME at Cloudflare,
plus update permission on this specific distribution.

## Separate spending controls

The setup policy can enable metrics on the media bucket and read the named
budget. The [spending stack](SPENDING.md) also creates IAM resources and
automation. Have an administrator deploy that reviewed stack with the actual
S3 signer and alert email. The S3 signer may differ from the instance role.
The stack only pauses direct signed S3 requests. It cannot suspend CloudFront
cache hits or guarantee a combined bill below $1,000. Review its download
alarm before enabling it with CloudFront because origin traffic counts too.
