from setuptools import setup, find_packages

from app import __version__

setup(
    name="conda-hello-world",
    version=__version__,
    packages=find_packages(),
    python_requires=">=3.11",
)
