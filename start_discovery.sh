#!/bin/bash
cd /Users/playplus/goim/goim
nohup /Users/playplus/go/bin/discovery -conf=/Users/playplus/goim/discovery/cmd/discovery/discovery.toml > logs/discovery.log 2>&1 &
echo $! > logs/discovery.pid
sleep 2
lsof -i :7171 | grep LISTEN
