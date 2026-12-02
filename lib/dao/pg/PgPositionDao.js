import { PositionDao } from '../PositionDao';
import { BusinessError } from '../../erreurs';
import { ligne, positionsAvecOrdres } from './outils';

export class PgPositionDao extends PositionDao {
  constructor(ctx, db) { super(ctx); this.db = db; }

  // La RLS ne renvoie que les positions du joueur connecté
  async findMine(statut) {
    return statut
      ? positionsAvecOrdres(this.db, 'statut = $1', [statut])
      : positionsAvecOrdres(this.db, 'true', []);
  }

  // Admin : la RLS (policy position_admin_lire) lui montre les positions de tout le monde
  async findOuvertes() {
    return positionsAvecOrdres(this.db, "statut = 'ouverte'", []);
  }

  // UPDATE direct des stops : droit sur ces 4 colonnes seulement, RLS sur la ligne,
  // et le trigger BEFORE UPDATE vérifie la cohérence avec le prix (RG6)
  async definirStops(positionId, champs) {
    const pos = await ligne(this.db, 'SELECT statut FROM position WHERE id = $1', [positionId]);
    if (!pos) throw new BusinessError('Position introuvable', 404);
    if (pos.statut !== 'ouverte') throw new BusinessError('Position déjà fermée');

    const valeurs = {};
    for (const [prix, pct] of [['stop_loss', 'stop_loss_pct'], ['take_profit', 'take_profit_pct']]) {
      if (!(prix in champs)) continue;
      const v = champs[prix] == null ? null : Number(champs[prix]);
      const p = v == null ? null : champs[pct] == null ? 100 : Number(champs[pct]); // 100 % par défaut
      if (p != null && !(Number.isInteger(p) && p >= 1 && p <= 100)) {
        throw new BusinessError('Le pourcentage vendu doit être un entier entre 1 et 100');
      }
      valeurs[prix] = v;
      valeurs[pct] = p;
    }
    // Les noms de colonnes viennent de la liste ci-dessus (jamais de la saisie) ;
    // les valeurs, elles, sont passées en paramètres $2, $3...
    const colonnes = Object.keys(valeurs);
    if (colonnes.length) {
      const set = colonnes.map((c, i) => `${c} = $${i + 2}`).join(', ');
      await this.db.query(`UPDATE position SET ${set} WHERE id = $1`, [positionId, ...colonnes.map((c) => valeurs[c])]);
    }
    return (await positionsAvecOrdres(this.db, 'id = $1', [positionId]))[0];
  }
}
