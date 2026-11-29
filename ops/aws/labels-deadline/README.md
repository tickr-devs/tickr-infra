# Labels deadline (AWS)

An independent deadline for the one-time spot labels machine the owner starts with
`aws ec2 run-instances` from the launch template `tickr-labels-auto` (tickr-bot
`ops/aws/training`). The machine's own power-off can fail; this does not depend on the machine.

Before each launch the owner arms a one-time EventBridge Scheduler entry. At the approved time
T_ext it invokes the Lambda `tickr-labels-deadline`, which:

1. finds every instance tagged `tickr-approval=<approval id>` (any state) and terminates every one
   that is not terminated yet, whether or not the launch response was ever seen;
2. polls until all of them are terminated (or gone), inside its 600 s timeout;
3. sends Telegram on any failure (bad input, refused or failed terminate, not terminated in time),
   and fails the invocation, so Lambda runs it twice more and the alarm
   `tickr-labels-deadline-failed` mails the owner through `tickr-bot-alarms`.

It is idempotent: a rerun only terminates what is still alive. No matching instance is logged and
is not an error. When it did terminate something, it also says so on Telegram (the in-guest stop
should have ended the machine first). The schedule deletes itself after it runs.

What it creates: the Lambda (Python, `lambda/deadline.py`), its role, its log group (14 days),
an Errors alarm, the empty secret `tickr-labels-deadline/telegram`, the schedule group
`tickr-labels-deadline` and the role the scheduler invokes the Lambda with. The training
template and the alarm topic are read by name; no remote state.

## Permissions

- Lambda role: `ec2:TerminateInstances` only on instances of this account and region that carry
  the `tickr-approval` tag and the `aws:ec2launchtemplate:id` tag of `tickr-labels-auto`;
  `ec2:DescribeInstances` on `*` (AWS cannot scope it); `secretsmanager:GetSecretValue` on its
  own Telegram secret only; writing to its own log group.
- Scheduler role: `lambda:InvokeFunction` on this Lambda only, assumable by EventBridge Scheduler
  only for schedules in the `tickr-labels-deadline` group of this account.
- The Telegram secret's resource policy denies reading it to every principal but the Lambda role.

## Cost

About 0.50 USD a month: the secret 0.40, the alarm 0.10. A run is a few API calls and at most
600 s at 128 MB (77 GB-s, under 0.01 USD even outside the free tier); the scheduler's first
14 million invocations a month are free; the logs are a few KB per run.

## Apply (owner, on the Mac)

```sh
cd ~/Development/tickr-infra/ops/aws/labels-deadline
terraform init
terraform apply
```

The plan reads `tickr-labels-auto` and `tickr-bot-alarms` by name, so the training and bot
stacks must be applied first. Commit `.terraform.lock.hcl` after the first `terraform init`.

Fill the Telegram secret with the bot's two Telegram values, through a pipe so they never sit on
a command line (source whichever untracked env file holds them):

```sh
( set -a; . ~/.config/tickr/env; set +a
  printf '{"TICKR_TELEGRAM_BOT_TOKEN":"%s","TICKR_TELEGRAM_CHAT_ID":"%s"}' \
    "$TICKR_TELEGRAM_BOT_TOKEN" "$TICKR_TELEGRAM_CHAT_ID" ) |
  aws secretsmanager put-secret-value --secret-id tickr-labels-deadline/telegram \
    --secret-string file:///dev/stdin > /dev/null && echo stored
```

## Arm a deadline (owner, before every run-instances)

`terraform output schedule_interface` prints the schedule name, group, Input JSON and the full
command with the real ARNs. Fill in `<APPROVAL_ID>` (letters, digits, `.`, `_`, `-`; it is also
the schedule name) and `<T_EXT_UTC>` (`YYYY-MM-DDThh:mm:ss`, UTC):

```sh
cd ~/Development/tickr-infra/ops/aws/labels-deadline
LAMBDA=$(terraform output -raw lambda_arn)
ROLE=$(terraform output -raw scheduler_role_arn)
APPROVAL=<APPROVAL_ID>
T_EXT=<T_EXT_UTC>

aws scheduler create-schedule --region us-east-1 \
  --name "labels-$APPROVAL" --group-name tickr-labels-deadline \
  --schedule-expression "at($T_EXT)" --schedule-expression-timezone UTC \
  --flexible-time-window Mode=OFF --action-after-completion DELETE \
  --target "{\"Arn\":\"$LAMBDA\",\"RoleArn\":\"$ROLE\",\"RetryPolicy\":{\"MaximumRetryAttempts\":3},\"Input\":\"{\\\"approval_id\\\":\\\"$APPROVAL\\\",\\\"tag_key\\\":\\\"tickr-approval\\\"}\"}"

# Must print the deadline back; launch only after this succeeds.
aws scheduler get-schedule --name "labels-$APPROVAL" --group-name tickr-labels-deadline \
  --query '[ScheduleExpression,State]'
```

Then launch with the approval tag (the other flags of the owner's launch block stay as they are):

```sh
aws ec2 run-instances --launch-template LaunchTemplateName=tickr-labels-auto \
  --tag-specifications "ResourceType=instance,Tags=[{Key=tickr-approval,Value=$APPROVAL}]" ...
```

Right after the launch, prove the deadline may terminate this machine without terminating it:

```sh
aws lambda invoke --function-name tickr-labels-deadline --cli-binary-format raw-in-base64-out \
  --payload "{\"approval_id\":\"$APPROVAL\",\"tag_key\":\"tickr-approval\",\"dry_run\":true}" \
  /dev/stdout
```

`"dry_run_allowed": ["i-..."]` = armed. A failure (Telegram and the alarm fire too) means the IAM
condition does not match the instance: terminate it by hand and tell the infra thread.

Disarm only after the machine is confirmed terminated:
`aws scheduler delete-schedule --name "labels-$APPROVAL" --group-name tickr-labels-deadline`.
A schedule left in place is harmless: at T_ext it finds nothing alive, logs it and deletes itself.

## Local check

```sh
python3 -m unittest discover -s ops/aws/labels-deadline/lambda -v
```

The tests run the Lambda's logic against stubbed EC2 and Secrets Manager clients (CI runs them).
