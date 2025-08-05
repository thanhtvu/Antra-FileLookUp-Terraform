
# Configure the AWS provider
provider "aws" {
  region = var.aws_region
}

# Data source to get availability zones
data "aws_availability_zones" "available" {}

#----------------------------------------------------------------
# NETWORKING
#----------------------------------------------------------------

# Create a Virtual Private Cloud (VPC)
resource "aws_vpc" "main" {
  cidr_block = var.vpc_cidr
  tags = {
    Name = "${var.project_name}-vpc"
  }
}

# Create an Internet Gateway for public subnets
resource "aws_internet_gateway" "gw" {
  vpc_id = aws_vpc.main.id
  tags = {
    Name = "${var.project_name}-igw"
  }
}

# Create public subnets
resource "aws_subnet" "public" {
  count             = length(var.public_subnet_cidrs)
  vpc_id            = aws_vpc.main.id
  cidr_block        = var.public_subnet_cidrs[count.index]
  availability_zone = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = true
  tags = {
    Name = "${var.project_name}-public-subnet-${count.index + 1}"
  }
}

# Create private subnets
resource "aws_subnet" "private" {
  count             = length(var.private_subnet_cidrs)
  vpc_id            = aws_vpc.main.id
  cidr_block        = var.private_subnet_cidrs[count.index]
  availability_zone = data.aws_availability_zones.available.names[count.index]
  tags = {
    Name = "${var.project_name}-private-subnet-${count.index + 1}"
  }
}

# Create an Elastic IP for the NAT Gateway
resource "aws_eip" "nat" {
  domain = "vpc"
  tags = {
    Name = "${var.project_name}-nat-eip"
  }
}

# Create a NAT Gateway for private subnets to access the internet
resource "aws_nat_gateway" "nat" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public[0].id
  tags = {
    Name = "${var.project_name}-nat-gw"
  }
}

# Routing for public subnets (to the Internet Gateway)
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.gw.id
  }
  tags = {
    Name = "${var.project_name}-public-rt"
  }
}
resource "aws_route_table_association" "public" {
  count          = length(aws_subnet.public)
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# Routing for private subnets (to the NAT Gateway)
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id
  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat.id
  }
  tags = {
    Name = "${var.project_name}-private-rt"
  }
}
resource "aws_route_table_association" "private" {
  count          = length(aws_subnet.private)
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

#----------------------------------------------------------------
# SECURITY
#----------------------------------------------------------------

# Security group for the Application Load Balancer (allows HTTP from anywhere)
resource "aws_security_group" "alb" {
  name        = "${var.project_name}-alb-sg"
  description = "Allow HTTP inbound traffic"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Security group for the EC2 instance (allows traffic from the ALB)
resource "aws_security_group" "ec2" {
  name        = "${var.project_name}-ec2-sg"
  description = "Allow traffic from ALB and SSH"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port       = 8080 # Spring Boot port
    to_port         = 8080
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

#----------------------------------------------------------------
# S3 BUCKETS
#----------------------------------------------------------------

# Bucket for storing uploaded files
resource "aws_s3_bucket" "file_uploads" {
  bucket = "${var.project_name}-file-uploads-${random_string.bucket_suffix.result}"

  tags = {
    Name = "${var.project_name}-file-uploads"
  }
}

# Block all public access to the uploads bucket
resource "aws_s3_bucket_public_access_block" "file_uploads" {
  bucket = aws_s3_bucket.file_uploads.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Bucket for storing the Spring Boot JAR file
resource "aws_s3_bucket" "code_storage" {
  bucket = "${var.project_name}-code-storage-${random_string.bucket_suffix.result}"

  tags = {
    Name = "${var.project_name}-code-storage"
  }
}

# Utility to create a random suffix for bucket names to ensure uniqueness
resource "random_string" "bucket_suffix" {
  length  = 8
  special = false
  upper   = false
}

#----------------------------------------------------------------
# DYNAMODB
#----------------------------------------------------------------

resource "aws_dynamodb_table" "file_metadata" {
  name         = "${var.project_name}-file-metadata"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "filename"

  attribute {
    name = "filename"
    type = "S"
  }

  # Enable DynamoDB Streams to trigger Lambda on new items
  stream_enabled   = true
  stream_view_type = "NEW_IMAGE" # Send the full new item to the stream

  tags = {
    Name = "${var.project_name}-file-metadata"
  }
}

#----------------------------------------------------------------
# IAM ROLES & POLICIES
#----------------------------------------------------------------

# IAM Role for the EC2 instance
resource "aws_iam_role" "ec2_role" {
  name = "${var.project_name}-ec2-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17",
    Statement = [{
      Action = "sts:AssumeRole",
      Effect = "Allow",
      Principal = {
        Service = "ec2.amazonaws.com"
      }
    }]
  })
}

# IAM Policy to allow EC2 to access S3 and DynamoDB
resource "aws_iam_policy" "ec2_policy" {
  name        = "${var.project_name}-ec2-policy"
  description = "Policy for EC2 to access S3, DynamoDB, and CloudWatch Logs"
  policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      # Statement 1: Permissions for S3 operations
      {
        Action = [
          "s3:PutObject",   # <--- ESSENTIAL: Allows generating a presigned URL to UPLOAD a file.
          "s3:GetObject"    # <--- ESSENTIAL: Allows the EC2 instance to download the JAR file from your code bucket.
        ],
        Effect   = "Allow",
        Resource = [
          "${aws_s3_bucket.file_uploads.arn}/*", # Grants permission on all objects INSIDE the uploads bucket.
          "${aws_s3_bucket.code_storage.arn}/*"  # Grants permission on all objects INSIDE the code bucket.
        ]
      },
      # Statement 2: Permissions for DynamoDB
      {
        Action = [
          "dynamodb:PutItem",
          "dynamodb:GetItem",
          "dynamodb:UpdateItem"
        ],
        Effect   = "Allow",
        Resource = aws_dynamodb_table.file_metadata.arn
      },
      # Statement 3: Permissions for CloudWatch Logs (for easier debugging)
      {
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "logs:DescribeLogStreams"
        ],
        Effect   = "Allow",
        Resource = "arn:aws:logs:*:*:*"
      }
    ]
  })
}


# Attach the policy to the EC2 role
resource "aws_iam_role_policy_attachment" "ec2_attach" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = aws_iam_policy.ec2_policy.arn
}

# Create an instance profile to attach the role to the EC2 instance
resource "aws_iam_instance_profile" "ec2_profile" {
  name = "${var.project_name}-ec2-profile"
  role = aws_iam_role.ec2_role.name
}

# IAM Role for the Lambda function
resource "aws_iam_role" "lambda_role" {
  name = "${var.project_name}-lambda-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17",
    Statement = [{
      Action = "sts:AssumeRole",
      Effect = "Allow",
      Principal = {
        Service = "lambda.amazonaws.com"
      }
    }]
  })
}

# IAM Policy for Lambda to query DynamoDB
resource "aws_iam_policy" "lambda_policy" {
  name        = "${var.project_name}-lambda-policy"
  description = "Policy for Lambda functions"
  policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      # Permissions for the Lookup Lambda
      {
        Action   = ["dynamodb:Query", "dynamodb:GetItem"],
        Effect   = "Allow",
        Resource = aws_dynamodb_table.file_metadata.arn
      },
      # Permissions for the Notification Lambda
      {
        Action = [
          "dynamodb:GetRecords",
          "dynamodb:GetShardIterator",
          "dynamodb:DescribeStream",
          "dynamodb:ListStreams"
        ],
        Effect   = "Allow",
        Resource = aws_dynamodb_table.file_metadata.stream_arn
      },
      {
        Action   = "sns:Publish",
        Effect   = "Allow",
        Resource = aws_sns_topic.file_notifications.arn
      },
      # Policy for writing logs
      {
        Action   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"],
        Effect   = "Allow",
        Resource = "arn:aws:logs:*:*:*"
      }
    ]
  })
}


# Attach policy to the Lambda role
resource "aws_iam_role_policy_attachment" "lambda_attach" {
  role       = aws_iam_role.lambda_role.name
  policy_arn = aws_iam_policy.lambda_policy.arn
}


#----------------------------------------------------------------
# COMPUTE (EC2, ALB)
#----------------------------------------------------------------

# Find the latest Amazon Linux 2 AMI
data "aws_ami" "amazon_linux" {
  most_recent = true
  owners      = ["amazon"]
  filter {
    name   = "name"
    values = ["amzn2-ami-hvm-*-x86_64-gp2"]
  }
}

# Create the EC2 instance for the Spring Boot app
resource "aws_instance" "app_server" {
  ami                    = data.aws_ami.amazon_linux.id
  instance_type          = "t3.micro"
  subnet_id              = aws_subnet.private[0].id
  vpc_security_group_ids = [aws_security_group.ec2.id]
  iam_instance_profile   = aws_iam_instance_profile.ec2_profile.name
  user_data              = file("${path.module}/user_data.sh")

  tags = {
    Name = "${var.project_name}-app-server"
  }
}

# Create an Application Load Balancer
resource "aws_lb" "main" {
  name               = "${var.project_name}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = [for subnet in aws_subnet.public : subnet.id]
}

# Create a target group for the ALB
resource "aws_lb_target_group" "app" {
  name     = "${var.project_name}-tg"
  port     = 8080
  protocol = "HTTP"
  vpc_id   = aws_vpc.main.id
  health_check {
    path = "/actuator/health" # Spring Boot Actuator health check endpoint
  }
}

# Attach the EC2 instance to the target group
resource "aws_lb_target_group_attachment" "app" {
  target_group_arn = aws_lb_target_group.app.arn
  target_id        = aws_instance.app_server.id
  port             = 8080
}

# Create a listener for the ALB to forward HTTP traffic
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = "80"
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

#----------------------------------------------------------------
# LAMBDA & API GATEWAY for File Lookup
#----------------------------------------------------------------

# Create a ZIP archive of the Lambda function code
data "archive_file" "lambda_zip" {
  type        = "zip"
  source_dir  = "${path.module}/lambda_code"
  output_path = "${path.module}/lambda_code.zip"
}

# Create the Lambda function
resource "aws_lambda_function" "file_lookup" {
  filename      = data.archive_file.lambda_zip.output_path
  function_name = "${var.project_name}-file-lookup"
  role          = aws_iam_role.lambda_role.arn
  handler       = "index.handler" # file is index.js, function is handler
  runtime       = "nodejs20.x"
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.file_metadata.name
    }
  }
}

# Create an API Gateway (HTTP API - simpler and cheaper)
resource "aws_apigatewayv2_api" "main" {
  name          = "${var.project_name}-api"
  protocol_type = "HTTP"
  cors_configuration {
    allow_origins = ["*"] # For development. In production, restrict this to your frontend URL.
    allow_methods = ["GET", "POST", "OPTIONS"]
    allow_headers = ["Content-Type", "Authorization"]
  }
}

# Create the integration between API Gateway and the Lambda function
resource "aws_apigatewayv2_integration" "lambda" {
  api_id           = aws_apigatewayv2_api.main.id
  integration_type = "AWS_PROXY"
  integration_uri  = aws_lambda_function.file_lookup.invoke_arn
}

# Create a route for the file lookup (e.g., GET /lookup/{filename})
resource "aws_apigatewayv2_route" "lookup" {
  api_id    = aws_apigatewayv2_api.main.id
  route_key = "GET /lookup/{filename}"
  target    = "integrations/${aws_apigatewayv2_integration.lambda.id}"
}

# Grant API Gateway permission to invoke the Lambda function
resource "aws_lambda_permission" "api_gw" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.file_lookup.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.main.execution_arn}/*/*"
}

#----------------------------------------------------------------
# SNS for Notifications
#----------------------------------------------------------------

resource "aws_sns_topic" "file_notifications" {
  name = "${var.project_name}-file-notifications"
}

#----------------------------------------------------------------
# NOTIFICATION LAMBDA
#----------------------------------------------------------------

data "archive_file" "notification_lambda_zip" {
  type        = "zip"
  source_dir  = "${path.module}/notification_lambda_code"
  output_path = "${path.module}/notification_lambda.zip"
}

resource "aws_lambda_function" "notification_processor" {
  filename      = data.archive_file.notification_lambda_zip.output_path
  function_name = "${var.project_name}-notification-processor"
  role          = aws_iam_role.lambda_role.arn
  handler       = "index.handler"
  runtime       = "nodejs20.x"
  source_code_hash = data.archive_file.notification_lambda_zip.output_base64sha256

  environment {
    variables = {
      SNS_TOPIC_ARN = aws_sns_topic.file_notifications.arn
    }
  }
}

# Trigger for the notification Lambda from the DynamoDB stream
resource "aws_lambda_event_source_mapping" "dynamo_trigger" {
  event_source_arn  = aws_dynamodb_table.file_metadata.stream_arn
  function_name     = aws_lambda_function.notification_processor.arn
  starting_position = "LATEST"
}


#----------------------------------------------------------------
# S3 & CLOUDFRONT FOR FRONTEND HOSTING
#----------------------------------------------------------------

# Create an S3 bucket to host the static React app files
resource "aws_s3_bucket" "frontend_hosting" {
  bucket = "${var.project_name}-frontend-hosting-${random_string.bucket_suffix.result}"

  tags = {
    Name = "${var.project_name}-frontend-hosting"
  }
}

# Configure the S3 bucket for static website hosting
resource "aws_s3_bucket_website_configuration" "frontend_hosting" {
  bucket = aws_s3_bucket.frontend_hosting.id

  index_document {
    suffix = "index.html"
  }
  error_document {
    key = "index.html"
  }
}

# Create an Origin Access Identity (OAI) for CloudFront
# This allows CloudFront to securely access files in the S3 bucket
# while the bucket itself remains private.
resource "aws_cloudfront_origin_access_identity" "oai" {
  comment = "OAI for ${var.project_name} frontend"
}

# Create a bucket policy that allows the OAI to read from the bucket
resource "aws_s3_bucket_policy" "frontend_hosting_policy" {
  bucket = aws_s3_bucket.frontend_hosting.id
  policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Effect    = "Allow",
        Principal = {
          AWS = aws_cloudfront_origin_access_identity.oai.iam_arn
        },
        Action    = "s3:GetObject",
        Resource  = "${aws_s3_bucket.frontend_hosting.arn}/*"
      }
    ]
  })
}

# Create a CloudFront distribution
resource "aws_cloudfront_distribution" "s3_distribution" {
  enabled             = true
  is_ipv6_enabled     = true
  default_root_object = "index.html"

  # --- Origin 1: The S3 bucket for the React frontend ---
  origin {
    domain_name = aws_s3_bucket.frontend_hosting.bucket_regional_domain_name
    origin_id   = "S3-${aws_s3_bucket.frontend_hosting.id}" # S3 Origin ID

    s3_origin_config {
      origin_access_identity = aws_cloudfront_origin_access_identity.oai.cloudfront_access_identity_path
    }
  }

  # --- Origin 2: The ALB for the backend API ---
  origin {
    domain_name = aws_lb.main.dns_name # Get the ALB's DNS name automatically
    origin_id   = "ALB-${var.project_name}" # ALB Origin ID

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "http-only" # CloudFront will talk to ALB over HTTP
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  # --- Cache Behavior 1 (Default): For the React App ---
  # This handles all traffic that doesn't match other behaviors
  default_cache_behavior {
    target_origin_id = "S3-${aws_s3_bucket.frontend_hosting.id}" # Route to S3
    allowed_methods  = ["GET", "HEAD", "OPTIONS"]
    cached_methods   = ["GET", "HEAD"]
    viewer_protocol_policy = "redirect-to-https"

    forwarded_values {
      query_string = false
      cookies {
        forward = "none"
      }
    }
  }

  # --- Cache Behavior 2 (API): For the Backend ---
  # This rule is for API traffic specifically. It must come before the default.
  ordered_cache_behavior {
    path_pattern     = "/api/*" # Match any request to /api/
    target_origin_id = "ALB-${var.project_name}" # Route to the ALB

    allowed_methods  = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods   = ["GET", "HEAD", "OPTIONS"]
    viewer_protocol_policy = "redirect-to-https"

    # For APIs, it's best to forward all headers and cookies and disable caching
    forwarded_values {
      query_string = true
      headers      = ["*"]
      cookies {
        forward = "all"
      }
    }
    min_ttl                = 0
    default_ttl            = 0
    max_ttl                = 0
  }

  # This custom error response is crucial for single-page applications (SPAs) like React.
  custom_error_response {
    error_caching_min_ttl = 0
    error_code            = 404
    response_code         = 200
    response_page_path    = "/index.html"
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }
}

resource "aws_cloudwatch_log_group" "app_logs" {
  name              = "/${var.project_name}/spring-boot-app"
  retention_in_days = 14 # Keep logs for 14 days
}
