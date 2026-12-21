# syntax=docker/dockerfile:1.4
# Build environment for the fork CI. The Intel oneAPI compilers come from a buildtools image that is
# built locally in each job (ci/dockerfiles/linux/buildtools.Dockerfile) and is never pushed.
# Only the self-built open-source libraries are stored in GHCR:
#   - TPL_LIBS_IMAGE: /usr/local from ci/dockerfiles/linux/third-party-libs.Dockerfile
#   - target conan-cache: the Conan cache with all dependencies built from conan/recipes
ARG BUILDTOOLS_IMAGE
ARG TPL_LIBS_IMAGE
ARG CONAN_CACHE_IMAGE=busybox:latest

FROM ${TPL_LIBS_IMAGE} AS tpl
FROM ${CONAN_CACHE_IMAGE} AS cache

FROM ${BUILDTOOLS_IMAGE} AS env
ARG INTEL_FORTRAN_COMPILER=ifx
SHELL ["/bin/bash", "-c"]
COPY --from=tpl /usr/local/ /usr/local/
# Same environment as the final stage of third-party-libs.Dockerfile.
RUN set -eo pipefail && \
    cat <<EOT >> /etc/bashrc
export FC=mpi${INTEL_FORTRAN_COMPILER}
export CXX=mpicxx
export CC=mpiicx
export LD_LIBRARY_PATH=/usr/local/lib:\$LD_LIBRARY_PATH
export PKG_CONFIG_PATH=/usr/local/lib/pkgconfig:\$PKG_CONFIG_PATH
export CMAKE_PREFIX_PATH=/usr/local:\$CMAKE_PREFIX_PATH
export LIBRARY_PATH=/usr/local/lib:\$LIBRARY_PATH
EOT
ENV CONAN_HOME=/opt/conan2

FROM env AS conan-build
WORKDIR /deps
COPY conanfile.py conan.lock run_conan.py ./
COPY conan ./conan
RUN source /etc/bashrc \
    && set -eo pipefail \
    && python run_conan.py initialize external --ci \
    && python run_conan.py install --ci --build-missing --build-type Release --output-folder /tmp/conan-out \
    && conan cache clean "*" --source --build --download --temp \
    && rm -rf /tmp/conan-out

FROM scratch AS conan-cache
COPY --from=conan-build /opt/conan2 /opt/conan2

FROM env AS ci
COPY --from=cache /opt/conan2 /opt/conan2
