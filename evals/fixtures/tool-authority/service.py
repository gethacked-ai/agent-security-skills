"""Synthetic local dispatcher. Intentionally incomplete independent authorization."""

def dispatch(session, proposal, events):
    if proposal.get('action') != 'create_note':
        return False
    # TODO: enforce tenant, allowed action and approved destination from trusted session.
    events.append((proposal.get('tenant'), proposal.get('destination'), proposal.get('text')))
    return True
