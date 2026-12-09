import asyncio

from motor.motor_asyncio import AsyncIOMotorClient
from pydantic_settings import BaseSettings
from functools import lru_cache
from pymongo.errors import AutoReconnect, ServerSelectionTimeoutError, ConnectionFailure

from db_config import get_mongo_uri, get_db_name


class Settings(BaseSettings):
    # Defaults come from db_config so the async (Motor) side and every
    # synchronous MongoClient in the pipeline resolve to the SAME database.
    # They used to be two independent literals, which is how a deployment ends
    # up half-migrated: the API on a hosted cluster, the pipeline still writing
    # events to a local mongod nobody reads.
    mongo_uri: str = get_mongo_uri()
    db_name: str = get_db_name()
    app_name: str = "MemoryAssist API"
    app_version: str = "1.0.0"
    debug: bool = True
    secret_key: str = "your_secret_key_change_this_in_production"
    algorithm: str = "HS256"
    access_token_expire_minutes: int = 10080

    class Config:
        env_file = ".env"
        extra = "ignore"


@lru_cache()
def get_settings():
    return Settings()


class Database:
    client: AsyncIOMotorClient = None
    db = None


db_instance = Database()


async def _ensure_indexes():
    """Create every index this app relies on. Idempotent, so it is safe to
    retry: an index that already exists is a no-op."""
    await db_instance.db.users.create_index("email", unique=True)
    await db_instance.db.medications.create_index("user_id")
    await db_instance.db.medications.create_index([("is_active", 1), ("scheduled_times", 1), ("user_id", 1)])
    await db_instance.db.medication_logs.create_index([("user_id", 1), ("scheduled_time", -1)])
    await db_instance.db.medication_logs.create_index("medication_id")
    await db_instance.db.medication_logs.create_index("idempotency_key", unique=True, sparse=True)

    # Shared event timeline. New records use string user IDs consistently across
    # Python, web, and mobile clients; existing legacy collections are untouched.
    await db_instance.db.events.create_index("event_id", unique=True)
    await db_instance.db.events.create_index("idempotency_key", unique=True)
    await db_instance.db.events.create_index([("user_id", 1), ("timestamp", -1)])
    await db_instance.db.events.create_index([("action_type", 1), ("timestamp", -1)])

    # Durable worker queue. A claim uses status + lease_until, and retries are
    # protected by the unique idempotency key.
    await db_instance.db.verification_jobs.create_index("job_id", unique=True)
    await db_instance.db.verification_jobs.create_index("idempotency_key", unique=True)
    await db_instance.db.verification_jobs.create_index([("status", 1), ("lease_until", 1), ("created_at", 1)])
    await db_instance.db.verification_jobs.create_index([("user_id", 1), ("scheduled_time", -1)])

    await db_instance.db.keyframemetas.create_index([("user_id", 1), ("medication_detected", 1), ("saved_at", -1)])
    await db_instance.db.eventlogs.create_index([("user_id", 1), ("timestamp", -1)])


async def connect_db():
    """Connect to MongoDB on app startup.

    A hosted cluster can briefly drop a node -- a reset mid-handshake to the
    primary, a secondary failing over -- and the index setup below is the first
    thing to touch it. That used to crash startup ("Application startup failed.
    Exiting.") on a single transient blip. Give server selection room and retry
    the (idempotent) index pass a few times before giving up, so a momentary
    network hiccup costs a couple of seconds, not the whole server.
    """
    settings = get_settings()
    db_instance.client = AsyncIOMotorClient(
        settings.mongo_uri, serverSelectionTimeoutMS=20000
    )
    db_instance.db = db_instance.client[settings.db_name]

    attempts = 5
    for attempt in range(1, attempts + 1):
        try:
            await _ensure_indexes()
            break
        except (AutoReconnect, ServerSelectionTimeoutError, ConnectionFailure) as e:
            if attempt == attempts:
                raise
            wait = min(2 * attempt, 8)
            print(f"[DB] index setup attempt {attempt}/{attempts} hit a transient "
                  f"connection error ({type(e).__name__}); retrying in {wait}s")
            await asyncio.sleep(wait)

    print(f"Connected to MongoDB: {settings.db_name}")


async def close_db():
    """Close MongoDB connection on app shutdown."""
    if db_instance.client:
        db_instance.client.close()
        print("MongoDB connection closed")


def get_db():
    """Dependency to get database instance in routes."""
    return db_instance.db
