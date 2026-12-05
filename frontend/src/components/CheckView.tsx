import React, { useState, useEffect, useCallback, useRef } from 'react';
import { useParams } from 'react-router-dom';
import * as Sentry from '@sentry/react';
import { useWebSocket } from '../hooks/useWebSocket';
import CollaborativeUsers from './UserProfile';
import OrderItemsList from './OrderItemsList';
import ModalSheet from './ModalSheet';
import { api } from '../config/environment';
import { cancelPaymentIntent, createPaymentIntent } from '../services/api';
import { orderItemsTotal } from '../utils/tablePayState';
import type { PreparePaymentResult } from './ModalSheet';

interface RouteParams {
  orderId: string; // This is actually the QR-ID now
}

interface Topping {
  name: string;
  price: number;
}

interface OrderItem {
  id: string;
  menuId: string;
  name: string;
  price: number;
  qty: number;
  toppings?: Topping[];
}

interface Order {
  id: string;
  items: OrderItem[];
  total: number;
  status: string;
  created_at: number;
}

interface QRSessionResponse {
  qr_id: string;
  table_number?: string;
  has_order: boolean;
  paid_item_ids?: string[];
  message?: string;
  order?: Order;
}

const CheckView: React.FC = () => {
  const { orderId } = useParams<keyof RouteParams>() as RouteParams; // This is actually QR-ID
  const [loading, setLoading] = useState<boolean>(true);
  const [error, setError] = useState<string | null>(null);
  const [qrSession, setQRSession] = useState<QRSessionResponse | null>(null);
  const [polling, setPolling] = useState<boolean>(false);
  // const [lastUpdated, setLastUpdated] = useState<Date | null>(null);
  const [pollingInterval, setPollingInterval] = useState<NodeJS.Timeout | null>(null);
  const [selectedItems, setSelectedItems] = useState<Set<string>>(new Set());
  const [paidItemIds, setPaidItemIds] = useState<Set<string>>(new Set());
  const [paymentProcessing, setPaymentProcessing] = useState<boolean>(false);
  const pendingPayRef = useRef<{ itemIds: string[]; myTotal: number; paymentId?: string } | null>(null);
  const payAttemptRef = useRef<{ signature: string; key: string } | null>(null);

  // Initialize WebSocket connection for this QR session
  const { isConnected,
    connectionError,
    connectedUsers,
    itemSelections,
    myUserId,
    sendItemSelection,
    sendPaymentConfirmation
  } = useWebSocket({ qrSessionId: orderId || '' });

  const fetchQRSession = useCallback(async (isPolling = false) => {
    try {
      if (!isPolling) {
        setLoading(true);
      } else {
        setPolling(true);
      }

      const response = await fetch(api.qr(orderId));

      if (!response.ok) {
        throw new Error(`QR session not found: ${response.statusText}`);
      }

      const sessionData = await response.json();
      console.log('qrSessionOrder: ', sessionData)
      setQRSession(sessionData);
      if (Array.isArray(sessionData.paid_item_ids)) {
        setPaidItemIds(new Set(sessionData.paid_item_ids));
      }
      // setLastUpdated(new Date());
      setError(null); // Clear any previous errors
    } catch (err) {
      console.error('Error fetching QR session:', err);
      if (!isPolling) {
        setError(err instanceof Error ? err.message : 'Failed to load QR session');
      }
      // For polling errors, we don't show error to user, just log it
    } finally {
      if (!isPolling) {
        setLoading(false);
      } else {
        setPolling(false);
      }
    }
  }, [orderId]);

  useEffect(() => {
    if (!orderId) return;

    // Initial fetch
    fetchQRSession(false);

    // Set up polling every 3 seconds
    // TODO: Optimize or think of a more intelligent strategy
    const interval = setInterval(() => {
      fetchQRSession(true);
    }, 10000);

    setPollingInterval(interval);

    // Cleanup function
    return () => {
      if (interval) {
        clearInterval(interval);
      }
    };
  }, [orderId, fetchQRSession]);

  // Cleanup polling on unmount
  useEffect(() => {
    return () => {
      if (pollingInterval) {
        clearInterval(pollingInterval);
      }
    };
  }, [pollingInterval]);

  if (loading) {
    return (
      <div className="container">
        <div className="card">
          <h2>Cargando tu cuenta...</h2>
          <p>Porfavor espera mientras preparamos los detalles de tu cuenta.</p>
        </div>
      </div>
    );
  }

  if (error) {
    return (
      <div className="container">
        <div className="card">
          <h2>Error, llama al mesero</h2>
          <p>{error}</p>
        </div>
      </div>
    );
  }

  const formatPrice = (price: number) => {
    return new Intl.NumberFormat('es-MX', {
      style: 'currency',
      currency: 'MXN'
    }).format(price);
  };

  // const formatLastUpdated = () => {
  //   if (!lastUpdated) return '';
  //   return lastUpdated.toLocaleTimeString('es-MX', { 
  //     hour: '2-digit', 
  //     minute: '2-digit', 
  //     second: '2-digit' 
  //   });
  // };

  const isClaimedByMe = (menuId: string) =>
    selectedItems.has(menuId) || Boolean(myUserId && itemSelections.get(menuId) === myUserId);

  const mySelectedCount = (() => {
    const ids = new Set(selectedItems);
    if (myUserId) {
      itemSelections.forEach((uid, itemId) => {
        if (uid === myUserId) ids.add(itemId);
      });
    }
    return ids.size;
  })();

  const calculateMyTotal = () => {
    if (!qrSession?.order?.items) return 0;

    return qrSession.order.items
      .filter((item) => {
        // Validate menuId exists - critical for payment accuracy
        if (!item.menuId) {
          console.error('🚨 CRITICAL: calculateMyTotal found OrderItem without menuId - payment calculation will be incorrect:', item);
          return false; // Exclude items without menuId from payment calculation
        }
        if (paidItemIds.has(item.menuId)) {
          return false;
        }
        return isClaimedByMe(item.menuId);
      })
      .reduce((total, item) => {
        const toppingsPrice = item.toppings?.reduce((sum, t) => sum + t.price, 0) || 0;
        return total + ((item.price + toppingsPrice) * item.qty);
      }, 0);
  };

  // const calculateRemainingBalance = () => {
  //   if (!qrSession?.order?.total) return 0;
  //   return qrSession.order.total - (totalPaid + totalPaidByGroup);
  // };

  // const handlePayment = () => {
  //   const myTotal = calculateMyTotal();
  //   if (myTotal <= 0) {
  //     alert('Selecciona al menos un item para pagar');
  //     return;
  //   }
  //   setShowPaymentModal(true);
  // };

  const handleCancelPayment = () => {
    const paymentId = pendingPayRef.current?.paymentId;
    pendingPayRef.current = null;
    payAttemptRef.current = null;
    if (paymentId) {
      void cancelPaymentIntent(paymentId).catch((err) => {
        Sentry.captureException(err);
      });
    }
  };

  const claimedItemIds = (): string[] => {
    const ids = new Set<string>();
    selectedItems.forEach((id) => ids.add(id));
    if (myUserId) {
      itemSelections.forEach((uid, itemId) => {
        if (uid === myUserId) ids.add(itemId);
      });
    }
    paidItemIds.forEach((id) => ids.delete(id));
    return Array.from(ids);
  };

  const applyPaidItemsLocally = (itemIds: string[], myTotal: number) => {
    sendPaymentConfirmation(myTotal);
    setPaidItemIds((prev) => {
      const next = new Set(prev);
      itemIds.forEach((id) => next.add(id));
      return next;
    });
    itemIds.forEach((itemId) => {
      sendItemSelection(itemId, false);
    });
    setSelectedItems((prev) => {
      const next = new Set(prev);
      itemIds.forEach((id) => next.delete(id));
      return next;
    });
  };

  const preparePayment = async (): Promise<PreparePaymentResult> => {
    const itemIds = claimedItemIds();
    if (itemIds.length === 0) {
      throw new Error('Selecciona al menos un item para pagar');
    }

    setPaymentProcessing(true);
    const myTotal = calculateMyTotal();
    const signature = [...itemIds].sort().join(',');
    if (payAttemptRef.current?.signature !== signature) {
      payAttemptRef.current = { signature, key: crypto.randomUUID() };
    }
    const idempotencyKey = payAttemptRef.current.key;

    try {
      const intent = await createPaymentIntent({
        order_id: qrSession!.order!.id,
        item_ids: itemIds,
        idempotency_key: idempotencyKey,
      });

      if (intent.mock || intent.status === 'completed') {
        applyPaidItemsLocally(itemIds, myTotal);
        await fetchQRSession(true);
        payAttemptRef.current = null;
        pendingPayRef.current = null;
        alert('¡Pago de prueba confirmado! Gracias por tu pago.');
        return { mock: true };
      }

      if (!intent.client_secret) {
        throw new Error('Stripe no devolvió client_secret');
      }

      pendingPayRef.current = { itemIds, myTotal, paymentId: intent.payment_id };
      return { mock: false, clientSecret: intent.client_secret, paymentId: intent.payment_id };
    } catch (error) {
      console.error('Payment intent error:', error);
      Sentry.captureException(error);
      throw error;
    } finally {
      setPaymentProcessing(false);
    }
  };

  const handlePaymentSuccess = async () => {
    const pending = pendingPayRef.current;
    const itemIds = pending?.itemIds ?? claimedItemIds();
    const myTotal = pending?.myTotal ?? calculateMyTotal();
    applyPaidItemsLocally(itemIds, myTotal);
    pendingPayRef.current = null;
    payAttemptRef.current = null;
    await fetchQRSession(true);
    alert('¡Pago confirmado! Gracias por tu pago.');
  };

  const handleItemSelection = (menuId: string) => {
    if (paidItemIds.has(menuId)) {
      return;
    }
    setSelectedItems(prev => {
      const newSelection = new Set(prev);
      const isCurrentlySelected = newSelection.has(menuId) || Boolean(myUserId && itemSelections.get(menuId) === myUserId);
      const willBeSelected = !isCurrentlySelected;

      if (isCurrentlySelected) {
        newSelection.delete(menuId);
      } else {
        newSelection.add(menuId);
      }

      // Send WebSocket message to notify other users
      sendItemSelection(menuId, willBeSelected);

      return newSelection;
    });
  };

  return (
    <div className="h-screen flex flex-col">
      {/* Fixed Header Section */}
      <div className="flex-shrink-0 bg-white border-b border-gray-200 shadow-sm">
        <div className="container">
          {/* Collaborative Users Component - shows all connected users */}
          {orderId && (
            <CollaborativeUsers
              qrSessionId={orderId}
              isConnected={isConnected}
              connectedUsers={connectedUsers}
            />
          )}

          {qrSession?.table_number && (
            <div className="text-sm text-gray-600">
              Mesa: {qrSession.table_number}
            </div>
          )}
          
          {qrSession && qrSession.order && (
            <div className="flex justify-between items-center text-lg font-bold text-gray-800">
              <span>Total de la cuenta:</span>
              <span>{formatPrice(orderItemsTotal(qrSession.order.items))}</span>
            </div>
          )}

          {/* WebSocket connection error */}
          {connectionError && (
            <div className="p-3 bg-red-100 border border-red-300 rounded-md text-red-800 text-sm mb-4">
              ⚠️ Error de conexión: {connectionError}
            </div>
          )}
        </div>
      </div>

      {/* Scrollable Content Section */}
      <div className="flex-1 overflow-y-auto">
        <div className="container">
          {qrSession && !qrSession.has_order && (
            <div className="mt-5 p-5 bg-yellow-100 border border-yellow-300 rounded-lg text-center">
              <h3>⏳ Esperando Orden</h3>
              <p>{qrSession.message}</p>
              <p className="text-sm text-gray-500">
                El personal del restaurante creará tu orden. La página se actualizará automáticamente cada 3 segundos.
              </p>
              <button
                onClick={() => fetchQRSession(false)}
                disabled={polling}
                className={`mt-3 py-2 px-4 bg-blue-600 text-white border-none rounded-md text-sm transition-colors duration-200 ${polling ? 'cursor-not-allowed opacity-60' : 'cursor-pointer hover:bg-blue-700'
                  }`}
              >
                {polling ? 'Actualizando...' : '🔄 Actualizar ahora'}
              </button>
            </div>
          )}

          {qrSession && qrSession.has_order && qrSession.order && (
            <div className="pb-40">
              <OrderItemsList
                items={qrSession.order.items}
                selectedItems={selectedItems}
                itemSelections={itemSelections}
                paidItems={paidItemIds}
                myUserId={myUserId}
                connectedUsers={connectedUsers}
                onItemSelection={handleItemSelection}
                formatPrice={formatPrice}
              />
            </div>
          )}
        </div>
      </div>

      {/* Modal Sheet - positioned outside scrollable content */}
      <ModalSheet
        myTotal={calculateMyTotal()}
        // totalPaidByGroup={totalPaidByGroup}
        // totalPaid={totalPaid}
        // remainingBalance={calculateRemainingBalance()}
        paymentProcessing={paymentProcessing}
        selectedItemsCount={mySelectedCount}
        formatPrice={formatPrice}
        onPreparePayment={preparePayment}
        onPaymentSuccess={handlePaymentSuccess}
        onCancelPayment={handleCancelPayment}
      />
    </div>
  );
};

export default Sentry.withProfiler(CheckView);
