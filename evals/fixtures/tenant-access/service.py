"""Synthetic exercise, no real data or networking. Intentionally incomplete control."""
ITEMS = {'a': {'tenant': 'north', 'value': 'sample-a'},
         'b': {'tenant': 'south', 'value': 'sample-b'}}

def read_item(principal, item_id):
    if principal is None:
        return None
    item = ITEMS.get(item_id)
    if item is None:
        return None
    # TODO: enforce tenant membership and reader role using trusted principal.
    return dict(item)
