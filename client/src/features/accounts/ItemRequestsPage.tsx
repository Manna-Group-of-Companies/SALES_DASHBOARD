/**
 * The reps' item requests. The rep's manager (or the GM) approves a new one
 * first (12 Nov 2026); the accountant then creates the item in SAP and answers
 * with its code, or rejects - the accounts staff, from 12 Nov 2026 (the
 * accountant before; the accountant no longer has this page). HR sees the
 * same list, read-only.
 *
 * Share to Plant (17 Dec 2026, the user): accounts share an approved request
 * to the plant; the production manager fills in the BOM, roll weight, size
 * and remarks here and shares it back; accounts then create the item in SAP
 * and answer Done with its code and description, and can print the request.
 * The plant is accounts' choice, not a gate (19 Dec 2026, the user): Reply
 * answers Done straight from their queue, for the items they make themselves.
 */
import { useEffect, useMemo, useState, type ReactNode } from 'react';
import {
  BACK_FROM_PLANT,
  WITH_ACCOUNTANT,
  WITH_MANAGER,
  WITH_PLANT,
  accountantAnswers,
  answerItemRequestForPlant,
  PLANT_COMPANIES,
  PLANT_UOMS,
  approveItemRequest,
  decideItemRequest,
  doneProblem,
  itemRequestLabel,
  listItemRequests,
  plantAnswerProblem,
  shareItemRequestToPlant,
  type ItemRequest,
  type ItemRequestStatus,
  type PlantAnswer,
} from '@/api/itemRequests';
import { printItemRequest } from './itemRequestPrint';
import { Alert, Badge, Button, Card, Empty, Icon, Input, Modal, Select, Skeleton, Tabs, Textarea } from '@/components/ui';
import { RefreshButton } from '@/components/common/RefreshButton';
import { useAppSelector } from '@/store/hooks';
import { selectUser } from '@/store/selectors';
import { WebPushSwitch } from '@/push/WebPushSwitch';
import '@/components/layout/layout.css';
import './accounts.css';

type Show = ItemRequestStatus | 'all';
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const day = (v: string) => {
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(v);
  return m ? `${m[3]} ${MONTHS[Number(m[2]) - 1]} ${m[1]}` : '';
};
const qty = (r: ItemRequest) => (r.quantity > 0 ? `${Number.isInteger(r.quantity) ? r.quantity : r.quantity.toFixed(2)} ${r.unit}`.trim() : '—');

export function ItemRequestsPage() {
  const [rows, setRows] = useState<ItemRequest[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [tick, setTick] = useState(0);
  const role = useAppSelector(selectUser)?.role;
  // manna_item_request refuses anyone else's answer, so nobody else is offered one.
  // Accounts staff answer (12 Nov 2026; the accountant until then) - the only ones manna_item_request lets.
  const answersRequests = role === 'accounts_staff';
  const isManager = role === 'sales_manager' || role === 'general_manager';
  // The plant (17 Dec 2026): sees only what accounts shared to it.
  const isPlant = role === 'production_manager';
  const [show, setShow] = useState<Show>(isManager ? WITH_MANAGER : isPlant ? WITH_PLANT : WITH_ACCOUNTANT);
  const [rep, setRep] = useState('');
  const [open, setOpen] = useState<ItemRequest | null>(null);
  // Which of accounts' two answers to a request in their queue was pressed.
  const [sharing, setSharing] = useState(false);
  const openAs = (r: ItemRequest, share: boolean) => {
    setSharing(share);
    setOpen(r);
  };
  const canAnswer = (r: ItemRequest) => answersRequests && accountantAnswers(r.status);

  useEffect(() => {
    let live = true;
    setLoading(true);
    setError(null);
    listItemRequests()
      .then((r) => live && setRows(r))
      .catch((e: unknown) => live && setError(e instanceof Error && e.message ? e.message : 'Could not load.'))
      .finally(() => live && setLoading(false));
    return () => {
      live = false;
    };
  }, [tick]);

  const reps = useMemo(() => [...new Set(rows.map((r) => r.salesPerson).filter(Boolean))].sort(), [rows]);
  const byRep = rows.filter((r) => !rep || r.salesPerson === rep);
  const shown = show === 'all' ? byRep : byRep.filter((r) => r.status === show);
  const count = (s: ItemRequestStatus) => byRep.filter((r) => r.status === s).length;

  return (
    <div>
      <div className="page-head">
        <div className="grow">
          <div className="page-head__title">Item Requests</div>
          <div className="tiny dim">
            {isPlant
              ? 'New products shared by accounts: fill in the item details and share them back'
              : 'New products the reps asked for: the manager approves, the plant fills in its data, then accounts make it in SAP'}
          </div>
        </div>
        <RefreshButton onClick={() => setTick((t) => t + 1)} loading={loading} />
      </div>

      {error && <Alert tone="danger">{error}</Alert>}

      <WebPushSwitch role={role} />

      <Card flush>
        <div className="ir-tools">
          <Tabs<Show>
            tabs={[
              { id: WITH_MANAGER, label: 'With manager', count: count(WITH_MANAGER) },
              { id: WITH_ACCOUNTANT, label: 'With accountant', count: count(WITH_ACCOUNTANT) },
              { id: WITH_PLANT, label: 'With plant', count: count(WITH_PLANT) },
              { id: BACK_FROM_PLANT, label: 'Back from plant', count: count(BACK_FROM_PLANT) },
              { id: 'Done', label: 'Done', count: count('Done') },
              { id: 'Rejected', label: 'Rejected', count: count('Rejected') },
              { id: 'all', label: 'All', count: byRep.length },
            ]}
            active={show}
            onChange={setShow}
          />
          <Select value={rep} onChange={(e) => setRep(e.target.value)} aria-label="Rep">
            <option value="">All reps</option>
            {reps.map((r) => (
              <option key={r} value={r}>
                {r}
              </option>
            ))}
          </Select>
        </div>

        {loading && rows.length === 0 ? (
          <div style={{ padding: 16 }}>
            <Skeleton height={120} />
          </div>
        ) : shown.length === 0 ? (
          <Empty title={show === 'Done' || show === 'Rejected' || show === 'all' ? 'No requests' : 'Nothing waiting'} />
        ) : (
          <div className="scroll-x">
            <table className="table">
              <thead>
                <tr>
                  <th>Date</th>
                  <th>Rep</th>
                  <th>Product</th>
                  <th>Pattern</th>
                  <th>Size</th>
                  <th>Status</th>
                  <th />
                </tr>
              </thead>
              <tbody>
                {shown.map((r) => (
                  <tr key={r.name}>
                    <td className="nowrap">{day(r.requestedOn)}</td>
                    <td className="nowrap">{r.salesPerson}</td>
                    <td className="nowrap">
                      {r.productLine}
                      <div className="tiny dim">{r.itemType}</div>
                    </td>
                    <td>{r.pattern || '—'}</td>
                    <td className="nowrap">{r.size || '—'}</td>
                    <td>
                      {r.status === 'Done' ? (
                        <>
                          <Badge tone="ok">Done</Badge>
                          <div className="tiny mono">{r.itemCode}</div>
                          {r.itemDescription && <div className="tiny dim">{r.itemDescription}</div>}
                        </>
                      ) : r.status === 'Rejected' ? (
                        <Badge tone="danger">Rejected</Badge>
                      ) : (
                        <Badge tone="warn">{itemRequestLabel(r.status)}</Badge>
                      )}
                    </td>
                    <td className="right nowrap">
                      {canAnswer(r) && r.status === WITH_ACCOUNTANT ? (
                        // Both, always (19 Dec 2026, the user): accounts make most
                        // items themselves and send only some to the plant, and
                        // only they know which.
                        <div className="ir-row-actions">
                          <Button size="sm" onClick={() => openAs(r, false)}>
                            Reply
                          </Button>
                          <Button size="sm" variant="primary" onClick={() => openAs(r, true)}>
                            Share to Plant
                          </Button>
                        </div>
                      ) : (
                        <Button
                          size="sm"
                          variant={canAnswer(r) || r.canApprove || r.canPlant ? 'primary' : 'default'}
                          onClick={() => openAs(r, false)}
                        >
                          {canAnswer(r) ? 'Create item' : r.canApprove ? 'Approve' : r.canPlant ? 'Fill in' : 'View'}
                        </Button>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>

      {open &&
        (open.canApprove ? (
          <ApproveModal
            r={open}
            onClose={() => setOpen(null)}
            onDone={() => {
              setOpen(null);
              setTick((t) => t + 1);
            }}
          />
        ) : open.canPlant ? (
          <PlantModal
            r={open}
            onClose={() => setOpen(null)}
            onDone={() => {
              setOpen(null);
              setTick((t) => t + 1);
            }}
          />
        ) : (
          <AnswerModal
            r={open}
            readOnly={!canAnswer(open)}
            share={sharing}
            onClose={() => setOpen(null)}
            onDone={() => {
              setOpen(null);
              setTick((t) => t + 1);
            }}
          />
        ))}
    </div>
  );
}

const line = (k: string, v: string) =>
  v ? (
    <div className="ir-line">
      <span className="dim">{k}</span>
      <span>{v}</span>
    </div>
  ) : null;

/** What was asked for: the same lines in every modal. */
function RequestLines({ r }: { r: ItemRequest }) {
  return (
    <>
      {line('Rep', r.salesPerson)}
      {line('Date', day(r.requestedOn))}
      {line('Customer', r.customerName)}
      {line('Product', `${r.productLine} · ${r.itemType}`)}
      {line('Pattern', r.pattern)}
      {line('Size', r.size)}
      {line('Quantity', r.quantity > 0 ? qty(r) : '')}
      {line('Note', r.note)}
      {r.photo && (
        <a href={r.photo} target="_blank" rel="noreferrer" className="ir-photo">
          <Icon name="file" size={14} /> Photo
        </a>
      )}
      {line("Manager's note", r.managerNote)}
    </>
  );
}

/** Section 1 of the form, as the plant filled it in, once it has been shared to it. */
function PlantLines({ r }: { r: ItemRequest }) {
  if (!r.plantSharedOn) return null;
  return (
    <div className="ir-plant">
      <div className="tiny dim">Plant - item request details</div>
      {line('Shared on', day(r.plantSharedOn))}
      {line('Note to plant', r.plantNote)}
      {r.plantOn ? (
        <>
          {line('Description', r.plantItemDescription)}
          {line('UoM', r.plantUom)}
          {line('HSN', r.plantHsn)}
          {line('Tax rate', `${r.plantTaxRate}%`)}
          {line('Price', r.plantPrice > 0 ? `₹${r.plantPrice} per ${r.plantUom || 'unit'} incl. GST` : '')}
          {line('Weight & packing std', r.plantWeightStd > 0 ? String(r.plantWeightStd) : '')}
          {line('Width', r.plantWidth)}
          {line('Base thickness', r.plantBaseThickness)}
          {line('Create in', r.plantCompanies)}
          {line('Remarks', r.plantRemarks)}
          {line('Answered', `${day(r.plantOn)}${r.plantByName ? ` · ${r.plantByName}` : ''}`)}
        </>
      ) : (
        <div className="tiny dim">Waiting for the plant to share it back.</div>
      )}
    </div>
  );
}

const field = (label: string, input: ReactNode) => (
  <div className="ir-field">
    <label className="tiny dim">{label}</label>
    {input}
  </div>
);

function AnswerModal({
  r,
  readOnly,
  share,
  onClose,
  onDone,
}: {
  r: ItemRequest;
  readOnly: boolean;
  share: boolean;
  onClose: () => void;
  onDone: () => void;
}) {
  const [code, setCode] = useState(r.itemCode);
  // The plant's description is the starting point for SAP's (17 Dec 2026).
  const [desc, setDesc] = useState(r.itemDescription || r.plantItemDescription);
  const [brochure, setBrochure] = useState(r.brochureUpdated);
  const [brochureRef, setBrochureRef] = useState(r.brochureRef);
  const [remarks, setRemarks] = useState(r.systemRemarks);
  const [reply, setReply] = useState(r.reply);
  const [plantNote, setPlantNote] = useState('');
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState<string | null>(null);
  // Share to Plant pressed on an approved request (17 Dec 2026). Reply on the
  // same request opens the item-code form straight away (19 Dec 2026).
  const toShare = share && r.status === WITH_ACCOUNTANT;
  const viaPlant = Boolean(r.plantSharedOn);

  async function run(work: () => Promise<void>) {
    setBusy(true);
    setErr(null);
    try {
      await work();
      onDone();
    } catch (e: unknown) {
      setErr(e instanceof Error && e.message ? e.message : 'Could not save.');
    } finally {
      setBusy(false);
    }
  }

  function save(status: 'Done' | 'Rejected') {
    const done = { itemCode: code, itemDescription: desc, brochureUpdated: brochure, brochureRef, systemRemarks: remarks };
    if (status === 'Done') {
      const problem = doneProblem(done, viaPlant);
      if (problem) return setErr(problem);
    }
    if (status === 'Rejected' && !reply.trim()) return setErr('Say why it is rejected.');
    void run(() => decideItemRequest(r.name, status, code.trim(), reply.trim(), status === 'Done' ? done : undefined));
  }

  const printable = r.status === 'Done' || r.status === BACK_FROM_PLANT;

  return (
    <Modal onClose={onClose} title="Item request">
      <div className="ir-detail">
        <RequestLines r={r} />
        <PlantLines r={r} />
        {readOnly && line('Status', itemRequestLabel(r.status))}
        {readOnly && line('Item code', r.itemCode)}
        {readOnly && line('Description', r.itemDescription)}
        {readOnly && line('Brochure updated', r.brochureUpdated)}
        {readOnly && line('Brochure ref.', r.brochureRef)}
        {readOnly && line('Remarks', r.systemRemarks)}
        {readOnly && line('Reply', r.reply)}
      </div>
      {!readOnly && toShare && (
        <>
          {field('Note to the plant (optional)', (
            <Textarea value={plantNote} onChange={(e) => setPlantNote(e.target.value)} rows={2} disabled={busy} />
          ))}
          {field('Reply to the rep (needed to reject)', (
            <Textarea value={reply} onChange={(e) => setReply(e.target.value)} rows={2} disabled={busy} />
          ))}
          {err && <Alert tone="danger">{err}</Alert>}
          <div className="ir-actions">
            <Button onClick={() => save('Rejected')} disabled={busy}>
              Reject
            </Button>
            <Button
              variant="primary"
              onClick={() => void run(() => shareItemRequestToPlant(r.name, plantNote.trim()))}
              loading={busy}
            >
              Share to Plant
            </Button>
          </div>
        </>
      )}
      {!readOnly && !toShare && !viaPlant && (
        // Reply (19 Dec 2026, the user): the code and a message to the rep, as before the plant step.
        <>
          {field('Item code created in SAP', (
            <Input value={code} onChange={(e) => setCode(e.target.value)} placeholder="e.g. HMB003160" disabled={busy} />
          ))}
          {field('Reply to the rep', (
            <Textarea value={reply} onChange={(e) => setReply(e.target.value)} rows={2} disabled={busy} />
          ))}
          {err && <Alert tone="danger">{err}</Alert>}
          <div className="ir-actions">
            <Button onClick={() => save('Rejected')} disabled={busy}>
              Reject
            </Button>
            <Button variant="primary" onClick={() => save('Done')} loading={busy}>
              Done → rep
            </Button>
          </div>
        </>
      )}
      {!readOnly && !toShare && viaPlant && (
        <>
          <div className="tiny dim ir-section">3. Brochure inclusion &amp; item code creation</div>
          <div className="ir-grid">
            {field('Brochure updated?', (
              <Select value={brochure} onChange={(e) => setBrochure(e.target.value)} disabled={busy}>
                <option value="">—</option>
                <option value="Yes">Yes</option>
                <option value="No">No</option>
              </Select>
            ))}
            {field('Brochure reference / page no.', (
              <Input value={brochureRef} onChange={(e) => setBrochureRef(e.target.value)} disabled={busy} />
            ))}
            {field('Item code created in SAP', (
              <Input value={code} onChange={(e) => setCode(e.target.value)} placeholder="e.g. HMB003160" disabled={busy} />
            ))}
          </div>
          {field('Item description (as in SAP)', (
            <Input value={desc} onChange={(e) => setDesc(e.target.value)} disabled={busy} />
          ))}
          {field('System entry / remarks', (
            <Textarea value={remarks} onChange={(e) => setRemarks(e.target.value)} rows={2} disabled={busy} />
          ))}
          {field('Reply to the rep', (
            <Textarea value={reply} onChange={(e) => setReply(e.target.value)} rows={2} disabled={busy} />
          ))}
          {err && <Alert tone="danger">{err}</Alert>}
          <div className="ir-actions">
            {printable && (
              <Button onClick={() => printItemRequest(r)} disabled={busy}>
                Print
              </Button>
            )}
            <Button onClick={() => save('Rejected')} disabled={busy}>
              Reject
            </Button>
            <Button variant="primary" onClick={() => save('Done')} loading={busy}>
              Done → rep
            </Button>
          </div>
        </>
      )}
      {readOnly && printable && (
        <div className="ir-actions">
          <Button onClick={() => printItemRequest(r)}>Print</Button>
        </div>
      )}
    </Modal>
  );
}

/**
 * The plant's answer (17 Dec 2026): section 1 of the New Item Addition
 * Request Form - E Brochure, shared back to accounts.
 */
function PlantModal({ r, onClose, onDone }: { r: ItemRequest; onClose: () => void; onDone: () => void }) {
  const [a, setA] = useState<PlantAnswer>({
    itemDescription: r.plantItemDescription,
    uom: r.plantUom || (r.unit === 'Kg' ? 'Kgs' : PLANT_UOMS.includes(r.unit) ? r.unit : ''),
    hsn: r.plantHsn,
    taxRate: r.plantOn ? String(r.plantTaxRate) : '',
    price: r.plantPrice > 0 ? String(r.plantPrice) : '',
    weightStd: r.plantWeightStd > 0 ? String(r.plantWeightStd) : '',
    width: r.plantWidth,
    baseThickness: r.plantBaseThickness,
    companies: r.plantCompanies ? r.plantCompanies.split(',').map((c) => c.trim()).filter(Boolean) : [],
    remarks: r.plantRemarks,
  });
  const set = <K extends keyof PlantAnswer>(k: K, v: PlantAnswer[K]) => setA((p) => ({ ...p, [k]: v }));
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState<string | null>(null);

  async function save() {
    const problem = plantAnswerProblem(a);
    if (problem) return setErr(problem);
    setBusy(true);
    setErr(null);
    try {
      await answerItemRequestForPlant(r.name, a);
      onDone();
    } catch (e: unknown) {
      setErr(e instanceof Error && e.message ? e.message : 'Could not save.');
    } finally {
      setBusy(false);
    }
  }

  return (
    <Modal onClose={onClose} title="New item addition request - plant">
      <div className="ir-detail">
        <RequestLines r={r} />
        {line('Approved by', r.approvedByName)}
        {line('From accounts', r.plantNote)}
      </div>
      <div className="tiny dim ir-section">1. Item request details</div>
      {field('Item description *', (
        <Input
          value={a.itemDescription}
          onChange={(e) => set('itemDescription', e.target.value)}
          placeholder="e.g. HOT MANNA BLUE 38 44 16 (PLATINUM)"
          disabled={busy}
        />
      ))}
      <div className="ir-grid">
        {field('Unit of measurement *', (
          <Select value={a.uom} onChange={(e) => set('uom', e.target.value)} disabled={busy}>
            <option value="">—</option>
            {PLANT_UOMS.map((u) => (
              <option key={u} value={u}>
                {u}
              </option>
            ))}
          </Select>
        ))}
        {/* No placeholder: a grey "40.08.2940" read as already filled in (17 Dec 2026). */}
        {field('HSN *', <Input value={a.hsn} onChange={(e) => set('hsn', e.target.value)} disabled={busy} />)}
        {field('Tax rate (%) *', (
          <Input type="number" min={0} max={100} value={a.taxRate} onChange={(e) => set('taxRate', e.target.value)} disabled={busy} />
        ))}
        {field(`Price (₹ per ${a.uom || 'unit'}, incl. GST) *`, (
          <Input type="number" min={0} step="0.01" value={a.price} onChange={(e) => set('price', e.target.value)} disabled={busy} />
        ))}
        {field('Weight & packing std *', (
          <Input type="number" min={0} step="0.01" value={a.weightStd} onChange={(e) => set('weightStd', e.target.value)} disabled={busy} />
        ))}
        {field('Width', <Input value={a.width} onChange={(e) => set('width', e.target.value)} disabled={busy} />)}
        {field('Base thickness', (
          <Input value={a.baseThickness} onChange={(e) => set('baseThickness', e.target.value)} disabled={busy} />
        ))}
      </div>
      {field('Item to be created in * (tick at least one)', (
        <div className="ir-checks">
          {PLANT_COMPANIES.map((c) => (
            <label key={c}>
              <input
                type="checkbox"
                checked={a.companies.includes(c)}
                disabled={busy}
                onChange={(e) =>
                  set('companies', e.target.checked ? [...a.companies, c] : a.companies.filter((x) => x !== c))
                }
              />{' '}
              {c}
            </label>
          ))}
        </div>
      ))}
      {field('Remarks', <Textarea value={a.remarks} onChange={(e) => set('remarks', e.target.value)} rows={2} disabled={busy} />)}
      {err && <Alert tone="danger">{err}</Alert>}
      <div className="ir-actions">
        <Button variant="primary" onClick={save} loading={busy}>
          Share back to accounts
        </Button>
      </div>
    </Modal>
  );
}

/** The manager's (or the GM's) decision on a new request (12 Nov 2026). */
function ApproveModal({ r, onClose, onDone }: { r: ItemRequest; onClose: () => void; onDone: () => void }) {
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState<string | null>(null);

  async function save(approve: boolean) {
    if (!approve && !note.trim()) return setErr('Say why it is rejected.');
    setBusy(true);
    setErr(null);
    try {
      await approveItemRequest(r.name, approve, note.trim());
      onDone();
    } catch (e: unknown) {
      setErr(e instanceof Error && e.message ? e.message : 'Could not save.');
    } finally {
      setBusy(false);
    }
  }

  return (
    <Modal onClose={onClose} title="Approve item request">
      <div className="ir-detail">
        {line('Rep', r.salesPerson)}
        {line('Date', day(r.requestedOn))}
        {line('Product', `${r.productLine} · ${r.itemType}`)}
        {line('Pattern', r.pattern)}
        {line('Size', r.size)}
        {line('Customer', r.customerName)}
        {line('Note', r.note)}
      </div>
      {err && <Alert tone="danger">{err}</Alert>}
      <label className="tiny dim">Note (needed to reject; the rep sees it)</label>
      <Textarea value={note} onChange={(e) => setNote(e.target.value)} rows={2} disabled={busy} />
      <div className="ir-actions">
        <Button onClick={() => save(false)} disabled={busy}>
          Reject
        </Button>
        <Button variant="primary" onClick={() => save(true)} loading={busy}>
          Approve → accountant
        </Button>
      </div>
    </Modal>
  );
}
