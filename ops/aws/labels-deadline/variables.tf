variable "region" {
  description = "AWS region of the labels machine and of this stack (us-east-1, where tickr-bot's ops/aws/training runs). Read by the provider and the IAM resource ARNs."
  type        = string
  default     = "us-east-1"
}

variable "labels_launch_template" {
  description = "Name of the launch template the owner starts the labels machine from (created by tickr-bot ops/aws/training, autorestart.tf). Its id limits ec2:TerminateInstances, through the aws:ec2launchtemplate:id tag EC2 puts on every instance launched from a template. Read at plan time by name, no remote state."
  type        = string
  default     = "tickr-labels-auto"
}

variable "approval_tag_key" {
  description = "Tag key whose value is the owner's approval id; the owner tags the labels machine with it at run-instances. ec2:TerminateInstances is allowed only on instances that carry it, and the Lambda refuses an input naming another key."
  type        = string
  default     = "tickr-approval"
}

variable "alarm_topic" {
  description = "Name of the existing SNS topic that mails the owner (created by ops/aws/bot). The Lambda's Errors alarm goes there, so a deadline failure reaches him even when Telegram does not. Read at plan time by name."
  type        = string
  default     = "tickr-bot-alarms"
}

variable "lambda_timeout_seconds" {
  description = "Lambda timeout in seconds (AWS maximum 900): the whole budget for terminate plus polling until every match is terminated. Spot machines usually reach terminated within 1-3 minutes."
  type        = number
  default     = 600
}

variable "lambda_memory_mb" {
  description = "Lambda memory in MB (AWS minimum 128); the function only makes a few API calls."
  type        = number
  default     = 128
}

variable "poll_seconds" {
  description = "Seconds between two describe calls while the Lambda waits for terminated (env POLL_SECONDS)."
  type        = number
  default     = 15
}

variable "margin_seconds" {
  description = "Seconds kept free before the Lambda timeout: polling stops, and the failure alert is sent, when less than poll_seconds + margin_seconds remain (env MARGIN_SECONDS)."
  type        = number
  default     = 30
}

variable "http_timeout_seconds" {
  description = "Timeout in seconds of the one Telegram sendMessage call (env HTTP_TIMEOUT_SECONDS)."
  type        = number
  default     = 10
}

variable "async_retries" {
  description = "How many times Lambda runs a failed scheduled invocation again (0-2, AWS async invoke setting). Safe because the function is idempotent: a rerun only terminates what is still alive."
  type        = number
  default     = 2
}

variable "max_event_age_seconds" {
  description = "Seconds after which Lambda drops a scheduled invocation it could not run (60-21600, AWS async invoke setting); the Errors alarm still mails the owner about the failed attempts."
  type        = number
  default     = 3600
}

variable "log_retention_days" {
  description = "Days the Lambda's CloudWatch log group keeps its lines (one of CloudWatch's allowed values)."
  type        = number
  default     = 14
}

variable "scheduler_retry_attempts" {
  description = "Delivery retries EventBridge Scheduler makes when invoking the Lambda fails (0-185); written into the documented create-schedule command, not into a resource."
  type        = number
  default     = 3
}
