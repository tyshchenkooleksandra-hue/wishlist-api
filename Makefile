.PHONY: install run docker-up docker-down test clean

# Install dependencies
# pip install -r requirements.txt
# Run locally
# python run.py
# Run with Docker
# docker compose up -d
# Stop Docker
# docker compose down
# View logs
# docker compose logs -f api
# Clean Docker
# docker compose down -v
# docker system prune -f
# Create migration
# alembic revision --autogenerate -m "$(name)"
# Apply migrations
# alembic upgrade head
# Check API health
# curl http://localhost:8000/health