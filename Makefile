.PHONY: init apply diff install-tools docker_build_ubuntu docker_run_ubuntu docker_build_fedora test sudo-xremap xremap

XDG_CONFIG_HOME ?= $(HOME)/.config

init: apply install-tools

apply:
	chezmoi init --source . --apply

diff:
	chezmoi diff --source .

install-tools:
	mise trust $(XDG_CONFIG_HOME)/mise/config.toml
	mise install

test:
	make docker_build_ubuntu

sudo-xremap:
	cd $(XDG_CONFIG_HOME)/systemd/user/ && \
	(sudo systemctl disable xremap.service || true) && \
	sudo systemctl enable ./xremap.service && \
	sudo systemctl start xremap.service && \
	sudo systemctl status xremap.service

xremap:
	sudo gpasswd -a $(USER) input && \
	echo 'KERNEL=="uinput", GROUP="input", TAG+="uaccess"' | sudo tee /etc/udev/rules.d/input.rules && \
	systemctl --user daemon-reload && \
	(systemctl --user disable xremap.service || true) && \
	systemctl --user enable --now xremap.service && \
	systemctl --user status xremap.service

# docker build by Dockerfile.ubuntu
docker_build_ubuntu:
	docker build -t test_ubuntu -f test/Dockerfile.ubuntu .

docker_run_ubuntu: docker_build_ubuntu
	docker run -it --rm test_ubuntu

docker_build_fedora:
	docker build -t test_fedora -f test/Dockerfile.fedora .
