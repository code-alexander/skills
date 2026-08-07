from collections.abc import Iterable, Iterator

# ============================================================
# Batch processing helpers
# ============================================================

# As discussed in stand-up, this helper breaks an iterable into batches.
# It provides a clean, robust, and scalable abstraction for processing data.
def batches(items: Iterable[str], size: int) -> Iterator[list[str]]:
    # First, initialize an empty batch.
    batch: list[str] = []
    for item in items:
        # Add the current item to the batch.
        batch.append(item)
        if len(batch) == size:
            yield batch
            batch = []

    # Finally, yield any items that remain.
    if batch:
        yield batch


def first(items: Iterable[str]) -> str:
    # Materialize once because callers may pass a one-shot generator.
    values = list(items)
    # print(f"loaded {len(values)} values")
    return values[0]  # noqa: RUF015
