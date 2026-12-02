import { PortefeuilleDao } from '../PortefeuilleDao';
import { Portefeuille } from '../../models/Portefeuille';
import { ligne } from './outils';

export class PgPortefeuilleDao extends PortefeuilleDao {
  constructor(ctx, db) { super(ctx); this.db = db; }

  // Pas de WHERE : la RLS ne laisse voir QUE le portefeuille de l'utilisateur connecté
  async findMine() {
    const r = await ligne(this.db, 'SELECT id, utilisateur_id, solde FROM portefeuille');
    return r ? new Portefeuille(r) : null;
  }
}
