
output "alb_dns_name" {
  description = "DNS name of the Application Load Balancer"
  value       = aws_lb.main.dns_name
}

output "api_gateway_invoke_url" {
  description = "The invoke URL for the API Gateway"
  value       = aws_apigatewayv2_api.main.api_endpoint
}

output "file_uploads_bucket_name" {
  description = "The name of the S3 bucket for file uploads"
  value       = aws_s3_bucket.file_uploads.id
}

output "code_storage_bucket_name" {
  description = "The name of the S3 bucket for storing the application JAR"
  value       = aws_s3_bucket.code_storage.id
}

output "dynamodb_table_name" {
  description = "The name of the DynamoDB table for file metadata"
  value       = aws_dynamodb_table.file_metadata.name
}

output "cloudfront_domain_name" {
  description = "The domain name of the CloudFront distribution for the frontend"
  value       = aws_cloudfront_distribution.s3_distribution.domain_name
}