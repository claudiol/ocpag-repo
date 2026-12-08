#!/bin/bash

ROOTDIR=$(git rev-parse --path-format=relative --show-toplevel)
git log --no-merges --pretty=format:"* %h - %s (%an)" > ${ROOTDIR}/CHANGES

