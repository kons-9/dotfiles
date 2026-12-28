.PHONY: init apply diff install-tools docker_build_ubuntu docker_run_ubuntu docker_build_fedora test

XDG_CONFIG_HOME ?= $(HOME)/.config

init: apply install-tools

apply:
	chezmoi init --source . --apply

diff:
	chezmoi diff --source .

install-tools:
	mise trust $(XDG_CONFIG_HOME)/mise/config.toml
	mise install
	bash initialize/kanata-linux.sh

test:
	make docker_build_ubuntu

# docker build by Dockerfile.ubuntu
docker_build_ubuntu:
	docker build -t test_ubuntu -f test/Dockerfile.ubuntu .

docker_run_ubuntu: docker_build_ubuntu
	docker run -it --rm test_ubuntu

docker_build_fedora:
	docker build -t test_fedora -f test/Dockerfile.fedora .
