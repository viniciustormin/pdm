# Empacota transforms.py e inferencia.py para os workers do Dataflow.
import setuptools

setuptools.setup(name="crimes-streaming", version="1.0", py_modules=["transforms", "inferencia"],
                 install_requires=["requests>=2.31"])
