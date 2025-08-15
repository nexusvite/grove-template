lint:
	PYTHONPATH=./ flake8 grove tests bin
	isort . --check

format:
	black --line-length 120 .
	isort .

test:
	pytest -v .

test.coverage:
	pytest --cov .
	coverage xml
