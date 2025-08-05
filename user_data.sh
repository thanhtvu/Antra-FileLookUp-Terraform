
#!/bin/bash
# Update system and install Java
sudo yum update -y
sudo yum install -y java-21-amazon-corretto-devel

# --- CloudWatch Agent Setup ---
# 1. Install the agent
sudo yum install -y amazon-cloudwatch-agent

# 2. Create the agent's configuration file
# This tells the agent to monitor /opt/app/app.log and send it to our log group
# Note: We're using the project name variable passed into the template.
sudo tee /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json <<EOF
{
  "agent": {
    "run_as_user": "root"
  },
  "logs": {
    "logs_collected": {
      "files": {
        "collect_list": [
          {
            "file_path": "/opt/app/app.log",
            "log_group_name": "/${project_name}/spring-boot-app",
            "log_stream_name": "{instance_id}"
          }
        ]
      }
    }
  }
}
EOF

# 3. Start the CloudWatch agent service
sudo /opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl -a fetch-config -m ec2 -c file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloud-agent.json -s

# --- Application Setup ---
mkdir /opt/app
aws s3 cp s3://file-upload-app-code-storage-op1kaljg/file-metadata-service-0.0.1-SNAPSHOT.jar /opt/app/app.jar

# Run the application
java -jar /opt/app/app.jar
