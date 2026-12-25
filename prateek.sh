#!/bin/bash

echo "================================"
echo "       LINUX SYSTEM INFO"
echo "================================"

echo "Current User: $(whoami)"
echo "Hostname: $(hostname)"
echo "Current Date: $(date)"
echo "Uptime: $(uptime -p)"

echo "--------------------------------"
echo "CPU Information:"
nproc

echo "--------------------------------"
echo "Memory Usage:"
free -h

echo "--------------------------------"
echo "Disk Usage:"
df -h

echo "--------------------------------"
echo "IP Address:"
hostname -I

echo "================================"
echo "       SCRIPT COMPLETED"
echo "================================"
