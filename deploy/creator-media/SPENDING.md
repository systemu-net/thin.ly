# Monthly media cost controls

The [CloudFormation stack](spending.yml) monitors one **$1,000** monthly budget
for all S3 and CloudFront spending in its billing scope, including CloudFront
flat-rate plans. Verify service names and the billing scope in Cost Explorer.
Other applications in the account can trigger the pause. Credits and refunds
are excluded. Rekognition has a separate $1,000 application allowance.

| Trigger | Result |
| --- | --- |
| Actual combined cost above $500 or $1,000 | Email the operator |
| Actual combined cost above $800 | Email and suspend signed S3 transfers |
| At least 100 GB downloaded in one five-minute period | Email and suspend signed S3 transfers |
| Pause function raises an error | Send a separate CloudWatch alert |

Every 15 minutes the function checks the latest reported budget amount.
The download alarm invokes it directly and independently of billing updates.
The pause attaches a deny policy to the IAM principal that signs creator media
URLs. Once IAM propagates it, existing and new signed browser GETs and PUTs
under `media/*` fail with 403, including private previews. Files stay intact.
Workers using header authentication can still process, preserve and delete
files. The separate avatar bucket, server-side imports, ongoing transfers,
storage, CloudFront caches and other principals can still incur charges.
The spike alarm includes internal downloads and origin fetches. It can pause
legitimate traffic even when spending is low.

[AWS billing updates can lag](https://docs.aws.amazon.com/cost-management/latest/userguide/budgets-managing-costs.html)
and [S3 request metrics are best effort](https://docs.aws.amazon.com/AmazonS3/latest/userguide/metrics-dimensions.html).
Neither trigger guarantees a maximum bill. CloudWatch, SNS and Lambda may
incur separate fees.

## Install in us-east-1

1. Use an administrator with budget, IAM, CloudFormation, Lambda, EventBridge, CloudWatch,
   Logs, SNS and S3 metrics access in the application account. Check current
   spending first. Test on a staging bucket and signer before production.
2. Find the signer on a deployed Rails worker with the production environment
   loaded. This prints the identity only.

   ```sh
   bundle exec rails runner 'puts Aws::STS::Client.new(region: "us-east-1", credentials: MediaStorage.backend.client.config.credentials).get_caller_identity.arn'
   ```

   Use the exact IAM user ARN or look up the IAM role ARN for the returned
   STS assumed role. Include its path. Check web and worker signers match,
   that the account matches, and that the signer has a free managed policy
   slot. Set `SIGNER_ARN`, `ALERT_EMAIL` and `MEDIA_BUCKET` in the operator shell.
3. Turn on the S3 request metrics filter. Confirm the ID is unused or already
   measures this prefix. Run the following from the repository root with the
   appropriate AWS CLI profile selected.

   ```sh
   aws s3api put-bucket-metrics-configuration --region us-east-1 --bucket "$MEDIA_BUCKET" \
     --id ThinlyMedia --metrics-configuration '{"Id":"ThinlyMedia","Filter":{"Prefix":"media/"}}'
   aws cloudformation deploy --region us-east-1 --stack-name thinly-media-cost \
     --template-file deploy/creator-media/spending.yml --capabilities CAPABILITY_IAM \
     --parameter-overrides "MediaBucket=$MEDIA_BUCKET" "SignerArn=$SIGNER_ARN" "AlertEmail=$ALERT_EMAIL" MonthlyUSD=1000
   ```

4. Confirm the SNS email subscription and any AWS Budgets email verification.
   Check that the budget is healthy and
   matches the selected services. Check for `BytesDownloaded` data in
   `AWS/S3` with the bucket and `FilterId=ThinlyMedia`. In staging, set a
   small `BurstBytes`, fetch a test image and verify both a previously signed
   read and a fresh upload fail while worker reads still succeed. Check the
   Lambda logs, scheduled invocations and alert delivery.

## Resume after a pause

Review reported spending, incoming traffic and the billing delay first.
The pause stays attached through month rollover. Once the alarm has cleared
and reported spending is below 80%, detach **only** the stack output
`PausePolicyArn` from `SigningPrincipal` in IAM. Verify a new upload and download.
If spending remains above 80%, the next scheduled check reapplies the pause.
Detach before
deleting the stack or changing signers.

## Before switching creator reads to CloudFront

Use a [flat-rate plan](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/flat-rate-pricing-plan.html)
for the media distribution. Confirm the plan is active before directing
traffic to it. Follow the CDN steps in [C6](../../DEPLOY_CHECKLIST.md#optional-cloudfront-deployment)
for origin access control and signed private URLs. Check that both public and
private reads resolve to the distribution. Remove direct browser GET access
after cutover and keep signed uploads working. Reassess the S3 spike alarm
because origin downloads will then include transfers with free bandwidth.
The plan covers one distribution and only offsets part of S3 storage.
